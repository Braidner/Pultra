package io.pultra.tv.ui

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRestorer
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Border
import androidx.tv.material3.Button
import androidx.tv.material3.ButtonDefaults
import androidx.tv.material3.Text
import coil.compose.AsyncImage
import coil.compose.AsyncImagePainter
import java.util.Locale

internal val Page = Color(0xFF09090D)
internal val Panel = Color(0xFF0E1018)
internal val Raised = Color(0xFF171B28)
internal val Ink = Color(0xFFDCE4F0)
internal val SoftInk = Color(0xFF9AAAC0)
internal val Red = Color(0xFFE53333)
internal val LightRed = Color(0xFFFF8787)
internal val Gold = Color(0xFFE3A93F)
internal val SafeHorizontal = 42.dp
internal val CardShape = RoundedCornerShape(10.dp)

@Composable
internal fun TvButton(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    primary: Boolean = false,
    active: Boolean = false,
    enabled: Boolean = true,
) {
    val background = if (primary) Red else if (active) Raised else Panel
    val foreground = if (primary) Color(0xFF1A0505) else Ink
    Button(
        onClick = onClick,
        modifier = modifier,
        enabled = enabled,
        colors = ButtonDefaults.colors(
            containerColor = background,
            contentColor = foreground,
            focusedContainerColor = if (primary) Color(0xFFFF5D5D) else Raised,
            focusedContentColor = foreground,
        ),
        shape = ButtonDefaults.shape(CardShape),
        border = ButtonDefaults.border(
            border = if (active) Border(androidx.compose.foundation.BorderStroke(1.dp, Red), shape = CardShape) else Border.None,
            focusedBorder = Border(androidx.compose.foundation.BorderStroke(2.dp, LightRed), shape = CardShape),
        ),
        scale = ButtonDefaults.scale(focusedScale = 1.05f),
        contentPadding = PaddingValues(horizontal = 18.dp, vertical = 8.dp),
    ) {
        Text(label, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
internal fun TvTextField(
    label: String,
    value: String,
    update: (String) -> Unit,
    modifier: Modifier = Modifier,
    keyboardType: KeyboardType = KeyboardType.Text,
    onDone: () -> Unit,
) {
    var focused by remember { mutableStateOf(false) }
    val keyboard = LocalSoftwareKeyboardController.current
    Column(modifier, verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Text(label, color = SoftInk, fontSize = 14.sp)
        BasicTextField(
            value,
            update,
            modifier = Modifier.fillMaxWidth()
                .onFocusChanged { focused = it.isFocused }
                .onPreviewKeyEvent {
                    if (it.key != Key.DirectionCenter && it.key != Key.Enter) return@onPreviewKeyEvent false
                    if (it.type == KeyEventType.KeyUp) keyboard?.show()
                    true
                }
                .background(Panel, CardShape)
                .border(if (focused) 2.dp else 1.dp, if (focused) LightRed else Raised, CardShape)
                .padding(horizontal = 15.dp, vertical = 12.dp),
            textStyle = TextStyle(color = Ink, fontSize = 17.sp),
            singleLine = true,
            cursorBrush = SolidColor(LightRed),
            visualTransformation = if (keyboardType == KeyboardType.Password) {
                PasswordVisualTransformation()
            } else VisualTransformation.None,
            keyboardOptions = KeyboardOptions(keyboardType = keyboardType, imeAction = ImeAction.Done),
            keyboardActions = KeyboardActions(onDone = { keyboard?.hide(); onDone() }),
            decorationBox = { inner ->
                Box {
                    if (value.isBlank()) {
                        Text(
                            when (keyboardType) {
                                KeyboardType.Uri -> "http://192.168.88.17:3000 или https://…"
                                KeyboardType.Password -> "Пароль Pultra"
                                else -> if (label == "Логин") "Имя пользователя Pultra" else "Название фильма или сериала"
                            },
                            color = SoftInk,
                            fontSize = 16.sp,
                        )
                    }
                    inner()
                }
            },
        )
    }
}

@Composable
internal fun InitialFocus(requester: FocusRequester) {
    LaunchedEffect(requester) {
        withFrame()
        requester.requestFocus()
    }
}

private suspend fun withFrame() = androidx.compose.runtime.withFrameNanos { }

@Composable
internal fun Heading(title: String) {
    Text(title, color = Ink, fontSize = 24.sp, fontWeight = FontWeight.Bold)
}

@Composable
internal fun Status(text: String, error: Boolean = false, modifier: Modifier = Modifier) {
    Text(text, modifier, color = if (error) LightRed else SoftInk, fontSize = 16.sp)
}

internal data class Tile(
    val id: String,
    val title: String,
    val poster: String?,
    val subtitle: String? = null,
    val progress: Int? = null,
    val action: () -> Unit,
)

@Composable
internal fun Art(
    image: String?,
    modifier: Modifier = Modifier,
    fallback: String? = null,
    fill: Color = Raised,
) {
    var useFallback by remember(image, fallback) { mutableStateOf(false) }
    Box(modifier.background(fill)) {
        val source = if (useFallback) fallback else image ?: fallback
        if (source != null) {
            AsyncImage(
                model = source,
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier.fillMaxSize(),
                onState = { if (it is AsyncImagePainter.State.Error && fallback != null && source != fallback) useFallback = true },
            )
        }
    }
}

@Composable
internal fun PosterCard(tile: Tile, modifier: Modifier = Modifier) {
    var focused by remember { mutableStateOf(false) }
    val scale by animateFloatAsState(if (focused) 1.055f else 1f, label = "focus")
    Column(
        modifier.width(124.dp)
            .graphicsLayer { scaleX = scale; scaleY = scale }
            .onFocusChanged { focused = it.isFocused }
            .clip(CardShape)
            .border(if (focused) 2.dp else 1.dp, if (focused) LightRed else Raised, CardShape)
            .background(Panel)
            .clickable(onClick = tile.action),
    ) {
        Box(Modifier.fillMaxWidth().height(171.dp)) {
            Art(tile.poster, Modifier.fillMaxSize())
            if (tile.poster == null) {
                Text(tile.title, Modifier.align(Alignment.Center).padding(10.dp), maxLines = 4,
                    overflow = TextOverflow.Ellipsis, color = SoftInk, fontSize = 16.sp)
            }
            tile.progress?.let {
                Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(4.dp).background(Raised)) {
                    Box(Modifier.fillMaxWidth(it.coerceIn(0, 100) / 100f).height(4.dp).background(Red))
                }
            }
        }
        Column(Modifier.height(67.dp).padding(horizontal = 9.dp, vertical = 6.dp)) {
            Text(tile.title, maxLines = 2, overflow = TextOverflow.Ellipsis, color = Ink, fontSize = 14.sp,
                lineHeight = 17.sp, fontWeight = FontWeight.SemiBold)
            tile.subtitle?.let { Text(it, maxLines = 1, color = SoftInk, fontSize = 12.sp) }
        }
    }
}

@Composable
internal fun PosterRail(title: String, tiles: List<Tile>) {
    if (tiles.isEmpty()) return
    Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Text(title, Modifier.padding(horizontal = SafeHorizontal), color = Ink, fontSize = 22.sp, fontWeight = FontWeight.Bold)
        LazyRow(
            modifier = Modifier.focusRestorer(),
            horizontalArrangement = Arrangement.spacedBy(15.dp),
            contentPadding = PaddingValues(horizontal = SafeHorizontal, vertical = 9.dp),
        ) {
            items(tiles, key = Tile::id) { PosterCard(it) }
        }
    }
}

@Composable
internal fun Backdrop(url: String?, modifier: Modifier = Modifier, fallback: String? = null) {
    Box(modifier) {
        Art(url, Modifier.fillMaxSize(), fallback, Panel)
        Box(
            Modifier.fillMaxSize().background(
                Brush.horizontalGradient(0f to Page, 0.38f to Page.copy(alpha = 0.88f), 1f to Page.copy(alpha = 0.12f)),
            ),
        )
        Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0.5f to Color.Transparent, 1f to Page)))
    }
}

internal fun clock(positionMs: Long): String {
    val seconds = positionMs.coerceAtLeast(0) / 1_000
    return String.format(Locale.ROOT, "%02d:%02d", seconds / 60, seconds % 60)
}

@Composable
internal fun Wordmark() {
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.width(26.dp).height(26.dp), contentAlignment = Alignment.Center) {
            for (diameter in listOf(26, 19, 12)) {
                Box(Modifier.width(diameter.dp).height(diameter.dp)
                    .border(1.5.dp, Red, RoundedCornerShape(50)))
            }
        }
        Text("Pultra", color = Ink, fontSize = 23.sp, fontWeight = FontWeight.Black)
    }
}
