package de.letzgo.stashy.data

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.FormBody
import okhttp3.Cookie
import okhttp3.CookieJar
import okhttp3.HttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.util.concurrent.TimeUnit

/** iOS: `StashConnectionProbe` + `LoginAuthHelper`. */
object ServerConnection {
    sealed interface Outcome {
        data class Stash(val version: String) : Outcome
        data class Failure(val message: String) : Outcome
    }

    private const val VERSION_QUERY = """{"query":"{ version { version } }"}"""

    /** Connection test / login: the shared client with a short overall cap, so a dead host fails fast. */
    private val probeClient by lazy {
        Net.client.newBuilder().readTimeout(30, TimeUnit.SECONDS).callTimeout(30, TimeUnit.SECONDS).build()
    }

    /** Only a GraphQL answer carrying Stash's version counts as connected (same rules as iOS). */
    suspend fun probe(baseURL: String, apiKey: String?, headers: List<ServerHTTPHeader> = emptyList(), timeoutMillis: Long? = null): Outcome = withContext(Dispatchers.IO) {
        val client = timeoutMillis?.let { probeClient.newBuilder().readTimeout(it, TimeUnit.MILLISECONDS).callTimeout(it, TimeUnit.MILLISECONDS).build() } ?: probeClient
        val request = Request.Builder().url("$baseURL/graphql").tag(Net.NoRewrite::class.java, Net.NoRewrite)
            .post(VERSION_QUERY.toRequestBody("application/json".toMediaType()))
            .apply {
                apiKey?.takeIf { it.isNotBlank() }?.let { header("ApiKey", it.trim()) }
                headers.filter { it.isUsable }.forEach { header(it.name.trim(), it.value.trim()) }
            }.build()
        try {
            client.newCall(request).execute().use { r ->
                val text = r.body?.string().orEmpty()
                // Stash 0.32+ refuses these before authentication, so "check the API key" would mislead.
                val body = text.lowercase()
                if (r.code == 403 && "public ip" in body) return@withContext Outcome.Failure(tr(R.string.hint_stash_refuses_public_ips_while))
                if (r.code == 400 && "invalid ip" in body) return@withContext Outcome.Failure(tr(R.string.hint_stash_rejected_reverse_proxy_in))
                if (r.code == 401 || r.code == 403) return@withContext Outcome.Failure(tr(R.string.hint_authentication_failed_check_api_key))
                val root = runCatching { Json.parseToJsonElement(text).obj }.getOrNull()
                val version = root?.get("data").obj?.get("version").obj?.get("version").stringOrNull
                if (!version.isNullOrEmpty()) return@withContext Outcome.Stash(version)
                val err = root?.get("errors").arr?.firstOrNull().obj?.get("message").stringOrNull
                if (!err.isNullOrEmpty()) return@withContext Outcome.Failure(tr(R.string.stash_rejected_request_arg, err))
                if (r.code !in 200..299) return@withContext Outcome.Failure(tr(R.string.server_error_http_arg, r.code))
                if (r.header("Content-Type").orEmpty().lowercase().contains("html"))
                    return@withContext Outcome.Failure(tr(R.string.hint_host_answered_with_web_page))
                Outcome.Failure(tr(R.string.hint_host_answered_but_not_as))
            }
        } catch (e: java.net.ConnectException) {
            Outcome.Failure(tr(R.string.error_connect_check_address_and_port))
        } catch (e: java.net.SocketTimeoutException) {
            Outcome.Failure(tr(R.string.connection_timed_out))
        } catch (e: java.net.UnknownHostException) {
            Outcome.Failure(tr(R.string.host_not_found))
        } catch (e: javax.net.ssl.SSLException) {
            Outcome.Failure(tr(R.string.hint_secure_connection_failed_check_http))
        } catch (e: Exception) {
            Outcome.Failure(e.message ?: tr(R.string.unknown_error))
        }
    }

    /** Logs in with username/password and reads the API key (`LoginAuthHelper.fetchAPIKey`). */
    suspend fun fetchAPIKey(baseURL: String, username: String, password: String, headers: List<ServerHTTPHeader> = emptyList()): String = withContext(Dispatchers.IO) {
        val client = probeClient.newBuilder()
            .cookieJar(MemoryCookieJar())
            .build()
        fun Request.Builder.custom() = apply { headers.filter { it.isUsable }.forEach { header(it.name.trim(), it.value.trim()) } }
        val login = Request.Builder().url("$baseURL/login").tag(Net.NoRewrite::class.java, Net.NoRewrite).custom()
            .post(FormBody.Builder().add("username", username).add("password", password).build()).build()
        client.newCall(login).execute().use { loginFailure(it.code, it.header("X-Stasharr-Two-Step"), it.header("Retry-After"))?.let { message -> throw Exception(message) } }
        val gql = Request.Builder().url("$baseURL/graphql").tag(Net.NoRewrite::class.java, Net.NoRewrite).custom()
            .post("""{"query": "{ configuration { general { apiKey } } }"}""".toRequestBody("application/json".toMediaType())).build()
        client.newCall(gql).execute().use { r ->
            if (r.code != 200) throw Exception(tr(R.string.hint_login_failed_graphql_request_failed, r.code))
            val key = Json.parseToJsonElement(r.body?.string().orEmpty()).obj?.get("data").obj?.get("configuration").obj
                ?.get("general").obj?.get("apiKey").stringOrNull
            if (!key.isNullOrEmpty()) return@withContext key
        }
        // Stasharr blanks the key for everyone but admins. Plain Stash does not know `me`.
        val rights = Request.Builder().url("$baseURL/graphql").tag(Net.NoRewrite::class.java, Net.NoRewrite).custom()
            .post(graphQLBody(AccountRightsParser.ME_QUERY)).build()
        val isStasharr = runCatching {
            client.newCall(rights).execute().use { AccountRightsParser.me(it.body?.string().orEmpty()) as? AccountRightsParser.Me.Account }
        }.getOrNull() != null
        throw Exception(tr(if (isStasharr) R.string.error_login_account_has_no_key else R.string.hint_api_key_not_found_in))
    }

    /** What the login page answered, null = signed in. Two-step verification and the rate limit are Stasharr's. */
    internal fun loginFailure(code: Int, twoStep: String?, retryAfter: String? = null): String? = when {
        code == 200 -> null
        code == 401 && !twoStep.isNullOrBlank() -> tr(R.string.error_login_two_step)
        code == 429 -> tr(R.string.hint_too_many_attempts_try_again, retryAfter?.trim()?.toIntOrNull() ?: 60)
        else -> tr(R.string.hint_login_failed_server_returned_status, code)
    }

    private fun graphQLBody(query: String) =
        kotlinx.serialization.json.buildJsonObject { put("query", kotlinx.serialization.json.JsonPrimitive(query)) }
            .toString().toRequestBody("application/json".toMediaType())

    /**
     * What the account may do; null = no usable answer (keep the last known one). `me` is asked
     * alone: plain Stash refuses the whole document over the unknown field.
     */
    suspend fun accountRights(config: ServerConfig): AccountRights? = withContext(Dispatchers.IO) {
        fun ask(query: String): String? = runCatching {
            val request = Request.Builder().url("${config.baseURL}/graphql").post(graphQLBody(query))
                .apply { config.requestHeaders().forEach { (name, value) -> header(name, value) } }.build()
            probeClient.newCall(request).execute().use { it.body?.string() }
        }.getOrNull()

        when (val me = AccountRightsParser.me(ask(AccountRightsParser.ME_QUERY).orEmpty())) {
            AccountRightsParser.Me.Unknown -> null
            AccountRightsParser.Me.PlainStash -> AccountRights()
            is AccountRightsParser.Me.Account -> AccountRights(
                isStasharr = true,
                role = me.role,
                canDownload = me.canDownload,
                canListFolders = me.role == AccountRole.Admin || !AccountRightsParser.isRefused(ask(AccountRightsParser.FOLDERS_QUERY).orEmpty()),
                hasSceneParts = AccountRightsParser.hasType(ask(AccountRightsParser.PART_QUERY).orEmpty()),
            )
        }
    }
}

/** Session cookie for the login → apiKey round trip only. */
private class MemoryCookieJar : CookieJar {
    private val cookies = mutableListOf<Cookie>()
    override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) { this.cookies.addAll(cookies) }
    override fun loadForRequest(url: HttpUrl): List<Cookie> = cookies.filter { it.matches(url) }
}

/**
 * iOS: `StashServerCapabilities`. Stash rejects a whole query over one unknown field or sort, so
 * anything newer than the oldest supported server is gated here. Unknown version = off.
 */
object ServerCapabilities {
    private const val VERSION_KEY_PREFIX = "stash_server_version_"

    /** Compose state, so sort menus and editors follow a late answer. */
    var supports032 by androidx.compose.runtime.mutableStateOf(false)
        internal set

    /** Stash 0.31: image phashes in Generate and Scan, merging performers (iOS `supports031`). */
    var supports031 by androidx.compose.runtime.mutableStateOf(false)
        internal set

    fun isAtLeast031(version: String?): Boolean {
        val parts = version?.trim()?.trimStart('v', 'V')?.takeWhile { it.isDigit() || it == '.' }
            ?.split('.')?.mapNotNull { it.toIntOrNull() }.orEmpty()
        if (parts.size < 2) return false
        return parts[0] > 0 || parts[1] >= 31
    }

    fun isAtLeast032(version: String?): Boolean {
        val parts = version?.trim()?.trimStart('v', 'V')?.takeWhile { it.isDigit() || it == '.' }
            ?.split('.')?.mapNotNull { it.toIntOrNull() }.orEmpty()
        if (parts.size < 2) return false
        return parts[0] > 0 || parts[1] >= 32
    }

    private fun applyVersion(version: String?) {
        // Stasharr has its own version numbers on top of Stash 0.32.
        val stasharr = ServerAccess.isStasharr
        supports032 = stasharr || isAtLeast032(version)
        supports031 = stasharr || isAtLeast031(version)
    }

    /** Call on app start and on a server switch: the last known answer, then the server's own. */
    suspend fun refresh(config: ServerConfig?) {
        StudioCountsStore.clear()
        TagSubtreeCountsStore.clear()
        applyVersion(config?.let { Prefs.string(VERSION_KEY_PREFIX + it.id) })
        if (config == null) return
        val outcome = ServerConnection.probe(config.baseURL, config.apiKey, config.customHeaders)
        if (outcome is ServerConnection.Outcome.Stash && ServerConfigManager.activeConfig?.id == config.id) {
            Prefs.setString(VERSION_KEY_PREFIX + config.id, outcome.version)
            applyVersion(outcome.version)
        }
    }

    // MARK: Account rights (Stasharr)

    internal const val RIGHTS_KEY_PREFIX = "stasharr_rights_"
    /** Not more than one re-read in this time after a refusal or a return to the app. */
    private const val RIGHTS_REREAD_MS = 15_000L
    /** Requests to a server never asked before wait this long for its first answer. */
    private const val FIRST_ANSWER_MS = 5_000L

    private val scope by lazy { CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate) }
    @Volatile private var reading: Job? = null
    @Volatile private var firstAnswer: Job? = null
    @Volatile private var lastRead = 0L

    /**
     * The active server or its login changed: the stored rights of exactly this server apply at
     * once (never those of the one before), the server's own answer follows.
     */
    fun serverActivated(config: ServerConfig?) {
        reading?.cancel()
        reading = null
        firstAnswer = null
        val stored = config?.let { storedRights(it.id) }
        ServerAccess.rights = stored ?: AccountRights()
        applyVersion(config?.let { Prefs.string(VERSION_KEY_PREFIX + it.id) })
        if (config == null) return
        readRights(config)
        if (stored == null) firstAnswer = reading
    }

    /** Back in the app: the admin may have changed the role. */
    fun rereadRights() {
        val config = ServerConfigManager.activeConfig ?: return
        if (reading?.isActive == true || android.os.SystemClock.elapsedRealtime() - lastRead < RIGHTS_REREAD_MS) return
        readRights(config)
    }

    /** The server refused something stashy thought was allowed. */
    internal fun noteForbidden(config: ServerConfig) {
        if (config.id == ServerConfigManager.activeConfig?.id) rereadRights()
    }

    internal suspend fun settle() {
        val job = firstAnswer ?: return
        withTimeoutOrNull(FIRST_ANSWER_MS) { job.join() }
        if (firstAnswer === job) firstAnswer = null
    }

    internal fun forgetRights(serverId: String) = Prefs.setString(RIGHTS_KEY_PREFIX + serverId, null)

    private fun storedRights(serverId: String): AccountRights? = Prefs.string(RIGHTS_KEY_PREFIX + serverId)
        ?.let { runCatching { Json.decodeFromString(AccountRights.serializer(), it) }.getOrNull() }

    private fun readRights(config: ServerConfig) {
        lastRead = android.os.SystemClock.elapsedRealtime()
        reading = scope.launch {
            ServerEndpointSelector.settle()
            val answer = ServerConnection.accountRights(config) ?: return@launch
            if (ServerConfigManager.activeConfig?.id != config.id) return@launch
            Prefs.setString(RIGHTS_KEY_PREFIX + config.id, Json.encodeToString(AccountRights.serializer(), answer))
            if (ServerAccess.rights != answer) {
                ServerAccess.rights = answer
                applyVersion(Prefs.string(VERSION_KEY_PREFIX + config.id))
            }
        }
    }
}

/** Reads the answers about the account. Pure (unit-tested). */
internal object AccountRightsParser {
    const val ME_QUERY = "{ me { role can_download } }"
    const val PART_QUERY = """{ __type(name: "ScenePart") { name } }"""
    const val FOLDERS_QUERY = "{ findFolders(filter: { per_page: 1 }) { count } }"

    sealed interface Me {
        data object PlainStash : Me
        data class Account(val role: AccountRole, val canDownload: Boolean) : Me
        /** No GraphQL answer, or an error that says nothing about roles. */
        data object Unknown : Me
    }

    private fun root(body: String) = runCatching { Json.parseToJsonElement(body).obj }.getOrNull()
    private fun errors(body: String) = root(body)?.get("errors").arr.orEmpty().mapNotNull { it.obj?.get("message").stringOrNull }

    fun me(body: String): Me {
        val errors = errors(body)
        if (errors.any { it.contains("Cannot query field") && it.contains("\"me\"") }) return Me.PlainStash
        val data = root(body)?.get("data").obj
        // An account the server cannot name, or a role stashy does not know, gets the least rights.
        if (errors.isNotEmpty() || data == null || "me" !in data) return Me.Unknown
        val me = data["me"].obj ?: return Me.Account(AccountRole.Viewer, canDownload = false)
        return Me.Account(AccountRole.from(me["role"].stringOrNull), (me["can_download"] as? kotlinx.serialization.json.JsonPrimitive)?.content == "true")
    }

    fun hasType(body: String): Boolean = root(body)?.get("data").obj?.get("__type").obj != null
    fun isRefused(body: String): Boolean = errors(body).any(GraphQL::isForbidden)
}
