package de.letzgo.stashy.data

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull

/** Role of the signed-in account on a Stasharr server. */
@Serializable
enum class AccountRole {
    Viewer, Editor, Admin;

    fun atLeast(other: AccountRole) = ordinal >= other.ordinal

    companion object {
        /** An unknown role gets the least rights. */
        fun from(raw: String?): AccountRole = when (raw?.trim()?.uppercase()) {
            "ADMIN" -> Admin
            "EDITOR" -> Editor
            else -> Viewer
        }
    }
}

/** What the active server lets this account do. The default is plain Stash: no roles, everything allowed. */
@Serializable
data class AccountRights(
    val isStasharr: Boolean = false,
    val role: AccountRole = AccountRole.Admin,
    val canDownload: Boolean = true,
    /** Accounts whose tier limits what they see may not list the library's folders. */
    val canListFolders: Boolean = true,
    /** `Scene.part` exists (Stasharr after v4.0). */
    val hasSceneParts: Boolean = false,
)

/**
 * Rights of the signed-in account (iOS: `ServerAccess`). Plain Stash has no roles and keeps
 * everything. Stasharr refuses what the role does not allow; stashy hides those parts and checks
 * again before every write ([check]), so a stale screen cannot send one either.
 */
object ServerAccess {
    /** Compose state: the UI follows a changed role at once. */
    var rights by mutableStateOf(AccountRights())
        internal set

    val isStasharr: Boolean get() = rights.isStasharr
    /** Edit metadata, markers, favourites, saved filters; run Scan, Generate, Auto-Tag, Identify; delete entries. */
    val canEdit: Boolean get() = rights.role.atLeast(AccountRole.Editor)
    /** Delete files, Clean, Backup, Optimise. */
    val canAdminister: Boolean get() = rights.role.atLeast(AccountRole.Admin)
    /** stashy always deletes a scene together with its file. */
    val canDeleteScenes: Boolean get() = canAdminister
    val canDownload: Boolean get() = rights.canDownload
    val canListFolders: Boolean get() = rights.canListFolders
    val hasSceneParts: Boolean get() = rights.hasSceneParts

    /** Mutations a viewer may run, as far as stashy uses them (Stasharr `internal/api/permissions.go`). */
    private val viewerMutations = setOf(
        "sceneIncrementO", "sceneDecrementO", "sceneAddO", "sceneDeleteO", "sceneResetO",
        "sceneSaveActivity", "sceneResetActivity",
        "sceneIncrementPlayCount", "sceneAddPlay", "sceneDeletePlay", "sceneResetPlayCount",
    )

    private val adminMutations = setOf(
        "deleteFiles", "moveFiles", "destroyFiles",
        "metadataClean", "metadataCleanGenerated", "optimiseDatabase", "backupDatabase", "anonymiseDatabase",
        "configureGeneral", "configureInterface", "configureDefaults", "configureDLNA", "configureScraping",
        "generateAPIKey",
    )

    private val fileDeletingMutations = setOf("sceneDestroy", "scenesDestroy", "imageDestroy", "imagesDestroy", "galleryDestroy")

    /** The role [field] needs; everything not listed is open to editors. */
    fun requiredRole(field: String, variables: JsonObject?): AccountRole {
        val input = variables?.get("input") as? JsonObject
        return when {
            field in viewerMutations -> AccountRole.Viewer
            // A viewer may only rate a scene.
            field == "sceneUpdate" && input != null && input.keys.all { it == "id" || it == "rating100" } -> AccountRole.Viewer
            field in adminMutations -> AccountRole.Admin
            field in fileDeletingMutations && (input?.get("delete_file") as? JsonPrimitive)?.booleanOrNull == true -> AccountRole.Admin
            else -> AccountRole.Editor
        }
    }

    fun allows(document: String, variables: JsonObject?, rights: AccountRights = this.rights): Boolean {
        if (!rights.isStasharr || rights.role == AccountRole.Admin) return true
        return MutationFields.of(document).all { rights.role.atLeast(requiredRole(it, variables)) }
    }

    /** Before every request: a write the role forbids is not sent at all. */
    fun check(document: String, variables: JsonObject?) {
        if (!allows(document, variables)) throw GraphQLError.Forbidden()
    }
}

/** Root fields of a GraphQL mutation document; empty for queries. */
internal object MutationFields {
    private val start = Regex("""(?m)^\s*mutation\b""")

    fun of(document: String): List<String> {
        val begin = start.find(document)?.range?.last?.plus(1) ?: return emptyList()
        val fields = mutableListOf<String>()
        var braces = 0
        var parens = 0
        var i = begin
        while (i < document.length) {
            val c = document[i]
            when {
                c == '#' -> { while (i < document.length && document[i] != '\n') i++; continue }
                c == '"' -> { i++; while (i < document.length && document[i] != '"') { if (document[i] == '\\') i++; i++ } }
                c == '(' -> parens++
                c == ')' -> parens--
                c == '{' && parens == 0 -> braces++
                c == '}' && parens == 0 -> { braces--; if (braces == 0) return fields }
                braces == 1 && parens == 0 && (c.isLetter() || c == '_') -> {
                    val from = i
                    while (i < document.length && (document[i].isLetterOrDigit() || document[i] == '_')) i++
                    var next = i
                    while (next < document.length && document[next].isWhitespace()) next++
                    // `alias: field` — the alias does not count, the field follows.
                    if (document.getOrNull(next) == ':') { i = next + 1; continue }
                    if (document.getOrNull(from - 1) != '@') fields += document.substring(from, i)
                    continue
                }
            }
            i++
        }
        return fields
    }
}
