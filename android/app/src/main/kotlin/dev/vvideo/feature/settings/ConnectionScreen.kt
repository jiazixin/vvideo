package dev.vvideo.feature.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import dev.vvideo.R
import dev.vvideo.ui.component.ActionIcon
import dev.vvideo.ui.component.VVButton
import dev.vvideo.ui.theme.LocalVVColors
import dev.vvideo.ui.theme.ServerGradient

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
    var tokenVisible by remember { mutableStateOf(false) }
    val addressError = when (state.message) {
        SettingsMessage.InvalidAddress -> R.string.invalid_address
        SettingsMessage.ConnectionFailed -> R.string.address_unreachable
        else -> null
    }
    val tokenError = state.message == SettingsMessage.AuthenticationFailed
    Scaffold(
        modifier = modifier,
        containerColor = colors.bgPage,
        topBar = {
            if (connection.configured) {
                TopAppBar(
                    expandedHeight = 56.dp,
                    title = { Text(stringResource(R.string.edit_connection)) },
                    navigationIcon = {
                        ActionIcon(
                            R.drawable.ic_back,
                            R.string.back,
                            onDone,
                            enabled = !state.busy,
                        )
                    },
                    colors = TopAppBarDefaults.topAppBarColors(containerColor = colors.bgSurface),
                )
            }
        },
    ) { padding ->
        Column(
            Modifier.fillMaxSize().padding(padding).statusBarsPadding().navigationBarsPadding()
                .imePadding().padding(horizontal = 24.dp),
        ) {
            Column(
                Modifier.weight(1f).verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                if (!connection.configured) {
                    Spacer(Modifier.height(40.dp))
                    Box(
                        Modifier.size(104.dp).align(Alignment.CenterHorizontally)
                            .background(ServerGradient, CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            painterResource(R.drawable.ic_play),
                            null,
                            tint = Color.White,
                            modifier = Modifier.size(52.dp),
                        )
                    }
                    Text(
                        stringResource(R.string.connect_title),
                        Modifier.align(Alignment.CenterHorizontally).padding(top = 16.dp),
                        style = MaterialTheme.typography.headlineSmall,
                    )
                    Text(
                        stringResource(R.string.connect_body),
                        color = colors.textSecondary,
                        style = MaterialTheme.typography.bodyMedium,
                    )
                    Spacer(Modifier.height(16.dp))
                }
                ProtocolSelector(scheme, enabled = !state.busy) {
                    scheme = it
                    onDismissMessage()
                }
                AddressField(
                    value = host,
                    onChange = { text ->
                        val pasted = splitPastedAddress(text)
                        host = pasted?.host ?: text
                        if (pasted != null) {
                            scheme = pasted.scheme
                            port = pasted.port
                        }
                        onDismissMessage()
                    },
                    label = stringResource(R.string.connection_host),
                    placeholder = stringResource(R.string.connection_host_hint),
                    keyboardType = KeyboardType.Uri,
                    enabled = !state.busy,
                    isError = addressError != null,
                )
                AddressField(
                    value = port,
                    onChange = {
                        port = it
                        onDismissMessage()
                    },
                    label = stringResource(R.string.connection_port),
                    placeholder = stringResource(R.string.connection_port_hint),
                    keyboardType = KeyboardType.Number,
                    enabled = !state.busy,
                    isError = addressError != null,
                )
                if (addressError != null) {
                    Text(
                        stringResource(addressError),
                        color = colors.error,
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
                Text(
                    stringResource(R.string.access_token),
                    color = colors.accentText,
                    style = MaterialTheme.typography.labelSmall,
                )
                OutlinedTextField(
                    token,
                    {
                        token = it
                        onDismissMessage()
                    },
                    Modifier.fillMaxWidth().heightIn(min = 52.dp),
                    singleLine = true,
                    enabled = !state.busy,
                    isError = tokenError,
                    shape = RoundedCornerShape(12.dp),
                    visualTransformation = if (tokenVisible) {
                        VisualTransformation.None
                    } else {
                        PasswordVisualTransformation()
                    },
                    keyboardOptions = KeyboardOptions(
                        keyboardType = KeyboardType.Password,
                        imeAction = ImeAction.Done,
                    ),
                    trailingIcon = {
                        ActionIcon(
                            R.drawable.ic_eye,
                            R.string.show_token,
                            { tokenVisible = !tokenVisible },
                        )
                    },
                    colors = OutlinedTextFieldDefaults.colors(
                        unfocusedContainerColor = colors.bgInput,
                        focusedContainerColor = colors.bgInput,
                    ),
                )
                if (tokenError) {
                    Text(
                        stringResource(R.string.token_wrong),
                        color = colors.error,
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
                Text(
                    stringResource(R.string.connection_hint),
                    color = colors.textSecondary,
                    style = MaterialTheme.typography.bodySmall,
                )
            }
            VVButton(
                stringResource(if (connection.configured) R.string.save_reconnect else R.string.connect),
                { onConnect(formatConnectionAddress(scheme, host, port), token) },
                Modifier.fillMaxWidth().padding(vertical = 16.dp),
                enabled = host.isNotBlank() && token.isNotBlank(),
                busy = state.busy,
            )
        }
    }
}

@Composable
private fun ProtocolSelector(scheme: ConnectionScheme, enabled: Boolean, onSelect: (ConnectionScheme) -> Unit) {
    val colors = LocalVVColors.current
    Text(
        stringResource(R.string.connection_scheme),
        color = colors.accentText,
        style = MaterialTheme.typography.labelSmall,
    )
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(colors.bgInput).selectableGroup(),
    ) {
        ConnectionScheme.entries.forEach { option ->
            val selected = option == scheme
            Box(
                Modifier.weight(1f).heightIn(min = 52.dp)
                    .background(if (selected) colors.accentSoft else Color.Transparent)
                    .selectable(selected = selected, enabled = enabled, role = Role.RadioButton) { onSelect(option) },
                contentAlignment = Alignment.Center,
            ) {
                val label = when (option) {
                    ConnectionScheme.Http -> R.string.connection_http
                    ConnectionScheme.Https -> R.string.connection_https
                }
                Text(stringResource(label), color = if (selected) colors.accentText else colors.textSecondary)
            }
        }
    }
}

@Composable
private fun AddressField(
    value: String,
    onChange: (String) -> Unit,
    label: String,
    placeholder: String,
    keyboardType: KeyboardType,
    enabled: Boolean,
    isError: Boolean,
) {
    val colors = LocalVVColors.current
    Text(label, color = colors.accentText, style = MaterialTheme.typography.labelSmall)
    OutlinedTextField(
        value = value,
        onValueChange = onChange,
        modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp),
        placeholder = { Text(placeholder) },
        singleLine = true,
        enabled = enabled,
        isError = isError,
        shape = RoundedCornerShape(12.dp),
        keyboardOptions = KeyboardOptions(keyboardType = keyboardType, imeAction = ImeAction.Next),
        colors = OutlinedTextFieldDefaults.colors(
            unfocusedContainerColor = colors.bgInput,
            focusedContainerColor = colors.bgInput,
        ),
    )
}

@androidx.compose.ui.tooling.preview.Preview(showBackground = true, fontScale = 1.5f)
@Composable
private fun ConnectionScreenPreview() {
    dev.vvideo.ui.theme.VVideoTheme {
        ConnectionScreen(state = SettingsUiState(), onDone = {}, onDismissMessage = {}, onConnect = { _, _ -> })
    }
}
