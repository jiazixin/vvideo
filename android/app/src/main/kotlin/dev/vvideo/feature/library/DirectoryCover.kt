package dev.vvideo.feature.library

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import coil3.ImageLoader
import coil3.compose.AsyncImage
import coil3.network.HttpException
import coil3.request.ImageRequest
import coil3.request.crossfade
import dev.vvideo.R
import dev.vvideo.data.library.remote.directoryCoverUrl
import dev.vvideo.data.settings.Connection
import dev.vvideo.ui.component.avatarColorIndex
import dev.vvideo.ui.theme.AvatarGradients
import dev.vvideo.ui.theme.LocalVVColors
import kotlinx.coroutines.delay

internal typealias DirectoryCoverContent = @Composable (directoryId: Long, version: String) -> Unit

@Composable
internal fun DirectoryCover(directoryId: Long, version: String, connection: Connection, loader: ImageLoader) {
    if (version.isEmpty()) {
        FolderArt(directoryId)
        return
    }
    val context = LocalContext.current
    key(directoryId, version, connection.id, connection.token) {
        var attempt by remember { mutableIntStateOf(0) }
        var unavailable by remember { mutableStateOf(false) }
        val request = remember(context) {
            ImageRequest.Builder(context).data(connection.directoryCoverUrl(directoryId, version))
                .crossfade(120).build()
        }
        if (unavailable) {
            FolderArt(directoryId)
        } else {
            // Recreate the painter for each retry even though the immutable URL stays the same.
            key(attempt) {
                var wait by remember { mutableStateOf<Long?>(null) }
                LaunchedEffect(wait) {
                    wait?.let {
                        delay(it)
                        attempt++
                    }
                }
                AsyncImage(
                    request,
                    contentDescription = null,
                    imageLoader = loader,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize().background(LocalVVColors.current.bgPlaceholder),
                    onError = {
                        val error = it.result.throwable
                        val response = (error as? HttpException)?.response
                        unavailable = response?.code == 404
                        wait = coverRetryDelay(error, attempt, response?.headers?.get("Retry-After"), response?.code)
                    },
                )
            }
        }
    }
}

@Composable
internal fun FolderArt(directoryId: Long) {
    val colors = LocalVVColors.current
    val gradient = remember(directoryId) { AvatarGradients[avatarColorIndex(directoryId.toString())] }
    Box(
        Modifier.fillMaxSize().background(colors.bgSurface).background(gradient, alpha = .22f),
        contentAlignment = Alignment.Center,
    ) {
        Icon(painterResource(R.drawable.ic_folder), null, Modifier.size(48.dp), tint = colors.textSecondary)
    }
}
