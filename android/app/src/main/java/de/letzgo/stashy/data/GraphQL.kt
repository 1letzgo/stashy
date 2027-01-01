package de.letzgo.stashy.data

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.serialization.DeserializationStrategy
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.serializer
import okhttp3.Call
import okhttp3.Callback
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/** iOS: `GraphQLNetworkError` (same messages). */
sealed class GraphQLError(message: String) : Exception(message) {
    object NoServerConfig : GraphQLError(tr(R.string.hint_server_configuration_is_missing_or))
    object Unauthorized : GraphQLError(tr(R.string.hint_api_key_is_invalid_or))
    class Server(code: Int, body: String?) : GraphQLError(tr(R.string.server_error_arg_arg, code, body?.take(200) ?: tr(R.string.unknown)))
    /** [serverMessages]: the server's own `errors[].message` texts (English, untranslated) — match on these, never on [message]. */
    class Query(message: String, val serverMessages: List<String> = emptyList()) : GraphQLError(tr(R.string.graphql_error_arg, message))
    /** Stasharr: the account's role does not allow this. */
    class Forbidden : GraphQLError(tr(R.string.error_account_not_allowed))
    class Decoding(cause: Throwable) : GraphQLError(tr(R.string.error_decode_response_arg, cause.message))
    class Network(cause: Throwable) : GraphQLError(networkMessage(cause))

    companion object {
        private fun networkMessage(e: Throwable) = when (e) {
            is java.net.ConnectException -> tr(R.string.hint_server_not_reachable_check_ip)
            is java.net.SocketTimeoutException -> tr(R.string.confirm_connection_timed_out_is_server)
            is java.net.UnknownHostException -> tr(R.string.host_not_found)
            else -> tr(R.string.network_error_arg, e.message)
        }
    }
}

/**
 * iOS: `GraphQLQueries` — loads the shared `.graphql` documents from assets and appends every
 * fragment they spread (`...SceneListFields` → `fragment_SceneListFields.graphql`), recursively.
 */
object GraphQLQueries {
    private val cache = ConcurrentHashMap<String, String>()
    private val spread = Regex("""\.\.\.\s*([A-Za-z_][A-Za-z0-9_]*)""")

    fun load(name: String): String = cache.getOrPut(name) {
        val base = raw(name)
        val fragments = linkedMapOf<String, String>()
        collect(base, fragments)
        (listOf(base) + fragments.values).joinToString("\n")
    }

    private fun raw(name: String): String =
        Prefs.appContext.assets.open(if (name.endsWith(".graphql")) name else "$name.graphql").bufferedReader().use { it.readText() }

    private fun collect(doc: String, into: LinkedHashMap<String, String>) {
        spread.findAll(doc).map { it.groupValues[1] }.filter { it != "on" }.forEach { frag ->
            if (frag in into || doc.contains("fragment $frag ")) return@forEach
            val text = runCatching { raw("fragment_$frag") }.getOrNull() ?: return@forEach
            into[frag] = text
            collect(text, into)
        }
    }
}

/** iOS: `GraphQLClient` actor. */
object GraphQL {
    private const val MAX_DATABASE_RETRIES = 3
    private val jsonType = "application/json".toMediaType()

    /** Runs a query (document text) and returns the `data` object. */
    suspend fun data(query: String, variables: JsonObject? = null): JsonObject {
        // The first answer about a new server's account decides what may be asked and sent.
        ServerCapabilities.settle()
        ServerAccess.check(query, variables)
        val document = if (ServerAccess.hasSceneParts) SceneParts.addTo(query) else query
        var attempt = 0
        while (true) {
            try {
                return perform(document, variables)
            } catch (e: DatabaseLocked) {
                attempt++
                if (attempt >= MAX_DATABASE_RETRIES) throw GraphQLError.Query(tr(R.string.error_database_is_locked))
                delay(attempt * 500L)
            }
        }
    }

    /** Loads `<name>.graphql` (with fragments) and runs it. */
    suspend fun named(name: String, variables: JsonObject? = null): JsonObject = data(GraphQLQueries.load(name), variables)

    /** Decodes `data.<field>` into [T]. */
    suspend inline fun <reified T> field(query: String, field: String, variables: JsonObject? = null): T {
        val data = data(query, variables)
        val element = data[field] ?: JsonNull
        return try { Json.decodeFromJsonElement(serializer<T>(), element) } catch (e: Exception) { throw GraphQLError.Decoding(e) }
    }

    fun <T> decode(strategy: DeserializationStrategy<T>, element: JsonElement): T =
        try { Json.decodeFromJsonElement(strategy, element) } catch (e: Exception) { throw GraphQLError.Decoding(e) }

    private class DatabaseLocked : Exception()

    private val operation = Regex("""\b(?:query|mutation)\s+(\w+)""")
    internal fun operationName(query: String): String = operation.find(query)?.groupValues?.get(1) ?: "unnamed"

    /** Stasharr's refusal, e.g. "forbidden: your account does not have permission for this action (tagCreate)". */
    internal fun isForbidden(serverMessage: String): Boolean = serverMessage.trimStart().startsWith("forbidden", ignoreCase = true)

    private suspend fun perform(query: String, variables: JsonObject?): JsonObject = withContext(Dispatchers.IO) {
        // A running endpoint probe decides the address first (local vs external).
        ServerEndpointSelector.settle()
        val config = ServerConfigManager.activeConfig?.takeIf { it.hasValidConfig } ?: throw GraphQLError.NoServerConfig
        val body = buildJsonObject {
            put("query", JsonPrimitive(query))
            // The Folder criterion moves to `files_filter.parent_folder` here (iOS `buildRequest`).
            if (variables != null) put("variables", FilterMapper.queryVariables(variables))
        }.toString()
        val request = Request.Builder()
            .url("${config.baseURL}/graphql")
            .post(body.toRequestBody(jsonType))
            .build()
        val call = Net.client.newCall(request).apply { timeout().timeout(Net.GRAPHQL_CALL_TIMEOUT_SECONDS, java.util.concurrent.TimeUnit.SECONDS) }
        val response = try { call.await() } catch (e: IOException) { ServerEndpointSelector.noteConnectionFailure(); throw GraphQLError.Network(e) }
        response.use { r ->
            val text = r.body?.string().orEmpty()
            val root = runCatching { Json.parseToJsonElement(text).jsonObject }.getOrNull()
            val errors = (root?.get("errors") as? JsonArray)?.mapNotNull { (it as? JsonObject)?.get("message")?.jsonPrimitive?.contentOrNull }.orEmpty()
            if (errors.any { it.lowercase().contains("database is locked") }) throw DatabaseLocked()
            when (r.code) {
                in 200..299 -> {}
                401 -> {
                    // iOS posts "AuthError401"; the shell shows "Authentication Required" once.
                    AuthEvents.reportUnauthorized(config.id)
                    throw GraphQLError.Unauthorized
                }
                else -> throw GraphQLError.Server(r.code, text)
            }
            val data = root?.get("data") as? JsonObject
            // Stasharr: the role changed meanwhile, or the account never had the right. Read it again.
            val forbidden = errors.any { isForbidden(it) }
            if (forbidden) ServerCapabilities.noteForbidden(config)
            if (data == null) {
                if (forbidden) throw GraphQLError.Forbidden()
                if (errors.any { it.contains("Cannot query field") }) throw GraphQLError.Query(tr(R.string.error_graphql_schema_not_compatible), errors)
                throw GraphQLError.Query(errors.firstOrNull() ?: tr(R.string.error_query_failed), errors)
            }
            // A refused write next to other data is still a refused write.
            if (forbidden && MutationFields.of(query).isNotEmpty()) throw GraphQLError.Forbidden()
            // Data and errors together: the field the server failed on is missing from the answer.
            if (errors.isNotEmpty()) android.util.Log.w("StashyGraphQL", "${operationName(query)}: partial answer, ${errors.take(3).joinToString("; ")}")
            data
        }
    }
}

suspend fun Call.await(): Response = suspendCancellableCoroutine { cont ->
    enqueue(object : Callback {
        override fun onResponse(call: Call, response: Response) = cont.resume(response)
        override fun onFailure(call: Call, e: IOException) { if (!cont.isCancelled) cont.resumeWithException(e) }
    })
    cont.invokeOnCancellation { runCatching { cancel() } }
}

// Small helpers for building variables.
fun vars(vararg pairs: Pair<String, Any?>): JsonObject = buildJsonObject { pairs.forEach { (k, v) -> put(k, v.toJson()) } }

fun Any?.toJson(): JsonElement = when (this) {
    null -> JsonNull
    is JsonElement -> this
    is String -> JsonPrimitive(this)
    is Number -> JsonPrimitive(this)
    is Boolean -> JsonPrimitive(this)
    is Map<*, *> -> buildJsonObject { this@toJson.forEach { (k, v) -> put(k.toString(), v.toJson()) } }
    is Iterable<*> -> JsonArray(this.map { it.toJson() })
    is Array<*> -> JsonArray(this.map { it.toJson() })
    else -> JsonPrimitive(this.toString())
}

val JsonElement?.stringOrNull: String? get() = (this as? JsonPrimitive)?.contentOrNull
val JsonElement?.obj: JsonObject? get() = this as? JsonObject
val JsonElement?.arr: JsonArray? get() = runCatching { this?.jsonArray }.getOrNull()
