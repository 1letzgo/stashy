package de.letzgo.stashy.data

import kotlinx.coroutines.CancellationException
import kotlinx.serialization.json.JsonObject

/**
 * iOS: `deleteSceneWithFiles` — the scene and its files go in one request, all or nothing. The
 * server keeps a file another scene still uses. The request is injectable for tests.
 */
object SceneDeletion {
    private const val DESTROY = "mutation DeleteScene(\$input: SceneDestroyInput!) { sceneDestroy(input: \$input) }"

    /** False = the server refused and nothing was removed. */
    suspend fun delete(
        scene: Scene,
        destroy: suspend (JsonObject) -> Boolean = { GraphQL.data(DESTROY, it)["sceneDestroy"]?.toString() == "true" },
        onDestroyed: (String) -> Unit = { SceneEvents.post(SceneEvent.Deleted(it)) },
    ): Boolean {
        // A part never takes the whole recording with it, not even as the last one left.
        val deletesFile = scene.part == null
        val deleted = try {
            destroy(vars("input" to mapOf("id" to scene.id, "delete_file" to deletesFile)))
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            false
        }
        if (deleted) onDestroyed(scene.id)
        return deleted
    }
}
