package dev.vvideo.feature.settings

import android.content.res.Configuration
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.error
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.tooling.preview.Preview
import androidx.compose.ui.unit.dp
import dev.vvideo.R
import dev.vvideo.ui.component.ActionIcon
import dev.vvideo.ui.component.VVButton
import dev.vvideo.ui.theme.AppTheme
import dev.vvideo.ui.theme.LocalVVColors
import dev.vvideo.ui.theme.ServerGradient

private val FieldShape = RoundedCornerShape(14.dp)
private const val STACKED_ADDRESS_FONT_SCALE = 1.3f

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ConnectionScreen(
    state: SettingsUiState,
    onDone: () -> Unit,
    onDismissMessage: () -> Unit,
    onConnect: (String, String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val connection = state.connection
    val colors = LocalVVColors.current
    val initial = remember(connection.address) { parseConnectionAddress(connection.address) }
    var scheme by rememberSaveable(connection.address) { mutableStateOf(initial.scheme) }
    var host by rememberSaveable(connection.address) { mutableStateOf(initial.host) }
    var port by rememberSaveable(connection.address) { mutableStateOf(initial.port) }
    // Credentials stay out of saved-instance state.
    var token by remember(connection.token) { mutableStateOf(connection.token) }
    val canConnect = host.isNotBlank() && token.isNotBlank()
    val submit = { if (canConnect && !state.busy) onConnect(formatConnectionAddress(scheme, host, port), token) }
    Scaffold(
        modifier = modifier,
        containerColor = colors.bgPage,
        topBar = {
            if (connection.configured) {
                TopAppBar(
                    expandedHeight = 56.dp,
                    title = { Text(stringResource(R.string.edit_connection)) },
                    navigationIcon = { ActionIcon(R.drawable.ic_back, R.string.back, onDone, enabled = !state.busy) },
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = colors.bgSurface),
                )
            }
        },
    ) { padding ->
        val glow = if (connection.configured) {
            Modifier
        } else {
            Modifier.background(
                Brush.verticalGradient(0f to colors.accentFill.copy(alpha = .12f), .45f to Color.Transparent),
            )
        }
        Column(
            Modifier.fillMaxSize().then(glow).padding(padding).consumeWindowInsets(padding)
                .padding(horizontal = 24.dp),
        ) {
            Column(Modifier.fillMaxWidth().weight(1f).verticalScroll(rememberScrollState())) {
                if (!connection.configured) ConnectionHero()
                Spacer(Modifier.height(if (connection.configured) 24.dp else 32.dp))
                SmartAddressField(
                    scheme = scheme,
                    host = host,
                    port = port,
                    enabled = !state.busy,
                    message = when (state.message) {
                        SettingsMessage.InvalidAddress -> stringResource(R.string.invalid_address)
                        SettingsMessage.ConnectionFailed -> stringResource(R.string.address_unreachable)
                        else -> null
                    },
                    onToggleScheme = {
                        scheme = if (scheme == ConnectionScheme.Http) ConnectionScheme.Https else ConnectionScheme.Http
                        onDismissMessage()
                    },
                    onHostChange = { text ->
                        val pasted = splitPastedAddress(text)
                        host = pasted?.host ?: text
                        if (pasted != null) {
                            scheme = pasted.scheme
                            port = pasted.port
                        }
                        onDismissMessage()
                    },
                    onPortChange = {
                        port = it
                        onDismissMessage()
                    },
                )
                Spacer(Modifier.height(20.dp))
                TokenField(
                    token = token,
                    onChange = {
                        token = it
                        onDismissMessage()
                    },
                    enabled = !state.busy,
                    message = if (state.message == SettingsMessage.AuthenticationFailed) {
                        stringResource(R.string.token_wrong)
                    } else {
                        null
                    },
                    onDone = submit,
                )
                Text(
                    stringResource(R.string.connection_hint),
                    Modifier.fillMaxWidth().padding(top = 16.dp),
                    textAlign = TextAlign.Center,
                    color = colors.textTertiary,
                    style = MaterialTheme.typography.bodySmall,
                )
            }
            VVButton(
                stringResource(if (connection.configured) R.string.save_reconnect else R.string.connect),
                submit,
                Modifier.fillMaxWidth().imePadding().navigationBarsPadding().padding(vertical = 16.dp),
                enabled = canConnect,
                busy = state.busy,
            )
        }
    }
}

@Composable
private fun ConnectionHero() {
    val colors = LocalVVColors.current
    Column(
        Modifier.fillMaxWidth().padding(top = 38.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(
            Modifier.size(68.dp).clip(RoundedCornerShape(20.dp)).background(ServerGradient),
            contentAlignment = Alignment.Center,
        ) {
            // The adaptive launcher foreground includes a safe-zone inset around the chevrons.
            Image(painterResource(R.drawable.ic_launcher_foreground), null, Modifier.requiredSize(94.dp))
        }
        Text(
            stringResource(R.string.connect_title),
            Modifier.padding(top = 16.dp),
            textAlign = TextAlign.Center,
            style = MaterialTheme.typography.headlineSmall,
            color = colors.textPrimary,
        )
        Text(
            stringResource(R.string.connect_body),
            Modifier.widthIn(max = 280.dp).padding(top = 8.dp),
            textAlign = TextAlign.Center,
            style = MaterialTheme.typography.bodyMedium,
            color = colors.textSecondary,
        )
    }
}

@Composable
private fun SmartAddressField(
    scheme: ConnectionScheme,
    host: String,
    port: String,
    enabled: Boolean,
    message: String?,
    onToggleScheme: () -> Unit,
    onHostChange: (String) -> Unit,
    onPortChange: (String) -> Unit,
) {
    val colors = LocalVVColors.current
    var hostFocused by remember { mutableStateOf(false) }
    var portFocused by remember { mutableStateOf(false) }
    val focused = hostFocused || portFocused
    val stacked = LocalConfiguration.current.fontScale >= STACKED_ADDRESS_FONT_SCALE
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        FieldLabel(stringResource(R.string.server_address), focused, Modifier.weight(1f))
        Text(
            stringResource(R.string.connection_scheme_hint),
            color = colors.textTertiary,
            style = MaterialTheme.typography.bodySmall,
        )
    }
    Spacer(Modifier.height(8.dp))
    Column(Modifier.fieldFrame(focused, message != null).padding(4.dp)) {
        val portInput: @Composable (Modifier) -> Unit = { modifier ->
            ConnectionInput(
                value = port,
                onChange = onPortChange,
                modifier = modifier.onFocusChanged { portFocused = it.isFocused },
                label = stringResource(R.string.connection_port),
                hint = stringResource(R.string.connection_port_hint),
                keyboardType = KeyboardType.Number,
                enabled = enabled,
                message = message,
                centered = !stacked,
            )
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            ProtocolChip(scheme, enabled, onToggleScheme)
            ConnectionInput(
                value = host,
                onChange = onHostChange,
                modifier = Modifier.weight(1f).padding(horizontal = 8.dp).onFocusChanged { hostFocused = it.isFocused },
                label = stringResource(R.string.connection_host),
                hint = stringResource(R.string.connection_host_hint),
                keyboardType = KeyboardType.Uri,
                enabled = enabled,
                message = message,
            )
            if (!stacked) {
                Text(":", color = colors.textTertiary)
                portInput(Modifier.width(64.dp))
            }
        }
        if (stacked) {
            HorizontalDivider(color = colors.divider, thickness = 1.dp)
            Row(Modifier.padding(horizontal = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.connection_port), color = colors.textSecondary)
                Spacer(Modifier.width(12.dp))
                portInput(Modifier.weight(1f))
            }
        }
    }
    FieldError(message)
}

@Composable
private fun ProtocolChip(scheme: ConnectionScheme, enabled: Boolean, onClick: () -> Unit) {
    val colors = LocalVVColors.current
    val label = stringResource(R.string.connection_scheme)
    Box(
        Modifier.clip(RoundedCornerShape(10.dp)).background(colors.accentSoft)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics {
                contentDescription = label
                stateDescription = scheme.prefix
            }.heightIn(min = 48.dp).padding(horizontal = 10.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            scheme.prefix,
            fontFamily = FontFamily.Monospace,
            fontWeight = FontWeight.Medium,
            style = MaterialTheme.typography.bodyMedium,
            color = colors.accentText,
            maxLines = 1,
        )
    }
}

@Composable
private fun TokenField(
    token: String,
    onChange: (String) -> Unit,
    enabled: Boolean,
    message: String?,
    onDone: () -> Unit,
) {
    val colors = LocalVVColors.current
    val label = stringResource(R.string.access_token)
    var focused by remember { mutableStateOf(false) }
    var visible by remember { mutableStateOf(false) }
    FieldLabel(label, focused)
    Spacer(Modifier.height(8.dp))
    Row(
        Modifier.fieldFrame(focused, message != null).padding(start = 14.dp, end = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(painterResource(R.drawable.ic_key), null, Modifier.size(20.dp), tint = colors.textTertiary)
        ConnectionInput(
            value = token,
            onChange = onChange,
            modifier = Modifier.weight(1f).padding(horizontal = 8.dp).onFocusChanged { focused = it.isFocused },
            label = label,
            hint = stringResource(R.string.connection_token_hint),
            keyboardType = KeyboardType.Password,
            enabled = enabled,
            message = message,
            transformation = if (visible) VisualTransformation.None else PasswordVisualTransformation(),
            onDone = onDone,
        )
        ActionIcon(
            R.drawable.ic_eye,
            if (visible) R.string.hide_token else R.string.show_token,
            { visible = !visible },
            enabled = enabled,
        )
    }
    FieldError(message)
}

@Composable
private fun Modifier.fieldFrame(focused: Boolean, invalid: Boolean): Modifier {
    val colors = LocalVVColors.current
    val stroke = when {
        invalid -> colors.error
        focused -> colors.accentFill
        else -> colors.divider
    }
    return fillMaxWidth().heightIn(min = 56.dp).background(colors.bgInput, FieldShape)
        .border(1.5.dp, stroke, FieldShape)
}

@Composable
private fun FieldLabel(label: String, focused: Boolean, modifier: Modifier = Modifier) {
    val colors = LocalVVColors.current
    Text(
        label,
        modifier,
        color = if (focused) colors.accentText else colors.textSecondary,
        style = MaterialTheme.typography.labelSmall,
    )
}

@Composable
private fun FieldError(message: String?) {
    if (message != null) {
        Text(
            message,
            Modifier.padding(top = 6.dp),
            color = LocalVVColors.current.error,
            style = MaterialTheme.typography.bodySmall,
        )
    }
}

@Composable
private fun ConnectionInput(
    value: String,
    onChange: (String) -> Unit,
    modifier: Modifier,
    label: String,
    hint: String,
    keyboardType: KeyboardType,
    enabled: Boolean,
    message: String?,
    centered: Boolean = false,
    transformation: VisualTransformation = VisualTransformation.None,
    onDone: (() -> Unit)? = null,
) {
    val colors = LocalVVColors.current
    val style = MaterialTheme.typography.bodyMedium.copy(
        color = colors.textPrimary,
        textAlign = if (centered) TextAlign.Center else TextAlign.Start,
    )
    BasicTextField(
        value = value,
        onValueChange = onChange,
        modifier = modifier.semantics {
            contentDescription = label
            if (message != null) error(message)
        },
        enabled = enabled,
        singleLine = true,
        textStyle = style,
        cursorBrush = SolidColor(colors.accentText),
        visualTransformation = transformation,
        keyboardOptions = KeyboardOptions(
            keyboardType = keyboardType,
            imeAction = if (onDone == null) ImeAction.Next else ImeAction.Done,
        ),
        keyboardActions = if (onDone == null) KeyboardActions.Default else KeyboardActions(onDone = { onDone() }),
        decorationBox = { input ->
            Box(
                Modifier.fillMaxWidth().heightIn(min = 48.dp),
                contentAlignment = if (centered) Alignment.Center else Alignment.CenterStart,
            ) {
                if (value.isEmpty()) {
                    Text(
                        hint,
                        style = style,
                        color = colors.textTertiary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                input()
            }
        },
    )
}

@Preview(name = "NightBlue", showBackground = true, uiMode = Configuration.UI_MODE_NIGHT_YES)
@Preview(name = "Day", showBackground = true, uiMode = Configuration.UI_MODE_NIGHT_NO)
@Preview(name = "Large text", showBackground = true, fontScale = 1.5f, widthDp = 320)
@Composable
private fun ConnectionScreenPreview() {
    AppTheme {
        ConnectionScreen(state = SettingsUiState(), onDone = {}, onDismissMessage = {}, onConnect = { _, _ -> })
    }
}
