@file:OptIn(ExperimentalLayoutApi::class, ExperimentalFoundationApi::class)

package com.relayium.android.ui

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.MailOutline
import androidx.compose.material3.FilterChip
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import com.relayium.android.R
import com.relayium.android.inbox.InboxConversation
import com.relayium.android.inbox.InboxConversationEntry
import com.relayium.android.inbox.InboxDeviceRow
import com.relayium.android.inbox.InboxDirectoryState
import com.relayium.android.inbox.InboxKeyHealth
import com.relayium.android.inbox.InboxManualCheck
import com.relayium.android.inbox.InboxModel
import com.relayium.android.inbox.InboxReceiving
import com.relayium.android.inbox.InboxSendCoordinator
import com.relayium.android.inbox.InboxSendStatus
import com.relayium.android.inbox.InboxSendTarget
import com.relayium.android.inbox.InboxTargetBlock
import com.relayium.android.inbox.InboxTargetCaveat
import com.relayium.protocol.inbox.InboxAutoAccept
import com.relayium.protocol.inbox.InboxManifestKind
import com.relayium.protocol.inbox.InboxDeviceErrorCode
import com.relayium.protocol.inbox.InboxTaskErrorCode
import com.relayium.protocol.inbox.InboxTaskState

/**
 * The Device Inbox surface: what this device will accept, what it can send to,
 * and what the two have actually exchanged.
 *
 * One vertically-stacked column of cards, hosted inside the app's own scroll
 * exactly like the other three surfaces, so a 320 dp screen at the largest font
 * scale reaches every control by scrolling rather than by an inner viewport that
 * competes with the outer one.
 *
 * Two honesty rules run through the whole file:
 *
 *  * **Nothing claims background delivery.** The policy says what this device
 *    permits; [InboxModel.State.receiving] says what it is doing, and the two
 *    are rendered separately because "auto" while the app is closed receives
 *    nothing at all.
 *  * **No control exists without a behaviour behind it.** Open, export and
 *    share appear only when the host supplied a handler and the entry actually
 *    published files; "send message" appears only for a device that announced it
 *    presents messages. A menu item that did nothing would be worse than its
 *    absence.
 */
@Composable
fun InboxScreen(
    state: InboxModel.State,
    actions: InboxActions,
    modifier: Modifier = Modifier,
) {
    Column(modifier = modifier, verticalArrangement = Arrangement.spacedBy(Metrics.section)) {
        val authority = state.authority
        ScreenHeader(
            title = stringResource(R.string.inbox_title),
            // Only once there is an account. Signed out, the card below is the
            // whole surface and carries the full explanation, so a supporting
            // line here would say the same thing twice on one screen.
            supporting = if (authority == null) {
                null
            } else {
                stringResource(R.string.inbox_intro)
            },
        )
        if (authority == null) {
            SignedOutCard(actions)
        } else {
            // KEYED ON THE AUTHORITY, which is the account AND its session
            // generation. Everything below remembers something — a selected
            // device, an open conversation, a draft, a loaded message body — and
            // ids repeat across accounts. Without this key, adopting another
            // account (or the same one again after a sign-out) could leave the
            // previous session's selection and its loaded message on screen.
            //
            // Written as if/else rather than early returns on purpose: a
            // non-local return out of one inline lambda through another produces
            // a synthetic class D8 cannot represent, and the release build fails
            // on it.
            key(authority) {
                if (!state.ready) {
                    InitialCard(state, actions)
                } else {
                    state.failure?.let { FailureCard(it, actions) }
                    StatusCard(state, actions)
                    PolicyCard(state, actions)
                    InboxAlertControl()
                    state.keyHealth?.let { KeyHealthCard(it, state.repairing, actions) }
                    if (state.awaitingAnswer.isNotEmpty()) PendingCard(state, actions)
                    DevicesCard(state, actions)
                    if (state.sends.isNotEmpty()) SendsCard(state, actions)
                    HistoryCard(state, actions)
                }
            }
        }
    }
}

/**
 * Everything the surface can ask for.
 *
 * Callbacks rather than a runtime reference, so this screen composes against a
 * value in a test exactly as it does against the live feature — and so the final
 * host adapter is a construction of this class and nothing else.
 *
 * [open], [export] and [share] are NULLABLE on purpose: they need a system
 * integration this component does not own, and a host that has not wired one
 * gets no control rather than a control that does nothing.
 */
class InboxActions(
    val signIn: () -> Unit = {},
    val retry: () -> Unit = {},
    val setPolicy: (InboxAutoAccept) -> Unit = {},
    val respond: (String, Boolean) -> Unit = { _, _ -> },
    val repairKey: () -> Unit = {},
    val chooseFiles: (InboxSendTarget) -> Unit = {},
    val sendText: (InboxSendTarget, String) -> Unit = { _, _ -> },
    val send: (String) -> Unit = {},
    val cancelSend: (String) -> Unit = {},
    /** Discard a durable send for good — the user's own decision, confirmed on
     *  the surface first. Not [cancelSend], which only pauses an attempt. */
    val discardSend: (String) -> Unit = {},
    val markRead: (Set<String>) -> Unit = {},
    val delete: (Set<String>) -> Unit = {},
    /** A message entry's own text, in either direction, read on demand so it
     *  never lives in saved state. Null means the body is genuinely not here. */
    val loadMessage: suspend (InboxConversationEntry) -> String? = { null },
    /** Wake the running receive loop for one pass now. Null hides Check now, so
     *  a host that has not wired it shows no control that does nothing. */
    val checkNow: (() -> Unit)? = null,
    val open: ((InboxConversationEntry) -> Unit)? = null,
    val export: ((InboxConversationEntry) -> Unit)? = null,
    val share: ((InboxConversationEntry) -> Unit)? = null,
)

// ── entry states ────────────────────────────────────────────────────────────

@Composable
private fun SignedOutCard(actions: InboxActions) {
    // The whole destination while signed out, so it is a real empty state:
    // one sentence and the single thing that can be done about it, full width
    // rather than a small button trailing off to the left of an empty screen.
    SectionCard {
        Text(
            stringResource(R.string.inbox_signed_out_body),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        PrimaryAction(
            label = stringResource(R.string.inbox_signed_out_action),
            onClick = actions.signIn,
        )
    }
}

/** Before the first answer there is nothing to show, so this is the whole
 *  surface — including the failure, because a first load that failed must not
 *  leave a spinner running forever. */
@Composable
private fun InitialCard(state: InboxModel.State, actions: InboxActions) {
    SectionCard {
        run {
            if (state.failure != null) {
                Text(
                    failureText(state.failure),
                    style = MaterialTheme.typography.bodyMedium,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                )
                PrimaryAction(
                    label = stringResource(R.string.inbox_retry),
                    onClick = actions.retry,
                )
            } else {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = androidx.compose.ui.Alignment.CenterVertically,
                ) {
                    CircularProgressIndicator()
                    Text(
                        stringResource(R.string.inbox_loading),
                        style = MaterialTheme.typography.bodyMedium,
                    )
                }
            }
        }
    }
}

@Composable
private fun FailureCard(failure: InboxModel.State.Failure, actions: InboxActions) {
    SectionCard {
        run {
            Text(
                failureText(failure),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.error,
                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
            )
            // A build central refuses, and a credential that is gone, are not
            // fixed by asking again. Offering a retry there would be a button
            // that cannot work.
            if (failure != InboxModel.State.Failure.UNSUPPORTED_BUILD &&
                failure != InboxModel.State.Failure.SIGNED_OUT
            ) {
                SecondaryAction(
                    label = stringResource(R.string.inbox_retry),
                    onClick = actions.retry,
                )
            }
        }
    }
}

@Composable
private fun failureText(failure: InboxModel.State.Failure): String = stringResource(
    when (failure) {
        InboxModel.State.Failure.NETWORK -> R.string.inbox_error_network
        InboxModel.State.Failure.SIGNED_OUT -> R.string.inbox_error_signed_out
        InboxModel.State.Failure.STORAGE -> R.string.inbox_error_storage
        InboxModel.State.Failure.LEDGER_FULL -> R.string.inbox_error_ledger_full
        InboxModel.State.Failure.KEY_REPAIR_UNAVAILABLE -> R.string.inbox_error_key_repair
        InboxModel.State.Failure.UNSUPPORTED_BUILD -> R.string.inbox_error_unsupported_build
        InboxModel.State.Failure.PROTOCOL -> R.string.inbox_error_protocol
    },
)

// ── receiving ───────────────────────────────────────────────────────────────

/**
 * What this device IS doing. Separate from the policy below because "auto"
 * while the app is closed receives nothing, and the two must not read as one
 * claim.
 */
@Composable
private fun StatusCard(state: InboxModel.State, actions: InboxActions) {
    // The status head: the discrete receiving state is its title (and its live
    // region), this device's name the line under it.
    StatusHero(
        icon = Icons.Filled.MailOutline,
        active = state.receiving == InboxReceiving.LISTENING || state.receiving == InboxReceiving.RECEIVING,
        title = receivingText(state.receiving),
        detail = state.deviceName?.let { stringResource(R.string.inbox_this_device, it) },
        modifier = Modifier.testTag("inbox-status"),
    ) {
        (state.directory as? InboxDirectoryState.Unavailable)?.let {
            InlineMessage(text = directoryText(it.problem), tone = MessageTone.ERROR)
        }
        CheckNow(state, actions)
    }
}

/**
 * **Check now: the running receiver asks central again, and says what it found.**
 *
 * It wakes the loop that is already running (`InboxRuntime.checkNow`) — never a
 * restart, so a delivery mid-download is untouched — and it is NOT Retry, which
 * re-reads the device list. Offered only while the loop is listening with no
 * failure of its own to recover from, or while a check is outstanding; disabled
 * and saying Checking… until the pass that answers it returns. The answer never
 * claims an arrival: that is the conversation's, from a durable receipt. Under
 * Ask it accepts nothing — held deliveries keep their own Receive and Decline.
 */
@Composable
private fun CheckNow(state: InboxModel.State, actions: InboxActions) {
    val check = actions.checkNow ?: return
    val checking = state.manualCheck == InboxManualCheck.CHECKING
    val offered = state.policy != InboxAutoAccept.OFF &&
        state.receiving == InboxReceiving.LISTENING && state.failure == null
    if (offered || checking) {
        SecondaryAction(
            label = stringResource(if (checking) R.string.inbox_checking else R.string.inbox_check_now),
            onClick = check,
            enabled = !checking,
            modifier = Modifier.testTag("inbox-check-now"),
        )
    }
    val answer = when (state.manualCheck) {
        InboxManualCheck.NONE, InboxManualCheck.CHECKING -> null
        InboxManualCheck.NOTHING_NEW -> R.string.inbox_check_nothing_new
        InboxManualCheck.CHECKED -> R.string.inbox_check_done
        InboxManualCheck.FAILED -> R.string.inbox_check_failed
    }
    if (answer != null) {
        InlineMessage(
            text = stringResource(answer),
            tone = if (state.manualCheck == InboxManualCheck.FAILED) MessageTone.WARNING else MessageTone.NEUTRAL,
            modifier = Modifier.testTag("inbox-check-result"),
            announce = true,
        )
    }
}

/** What this device PERMITS. The foreground limit is the group's footnote, so
 *  it is stated wherever the policy is chosen and can never be closed. */
@Composable
private fun PolicyCard(state: InboxModel.State, actions: InboxActions) {
    SectionCard(
        title = stringResource(R.string.inbox_receive_title),
        footnote = stringResource(R.string.inbox_foreground_note),
    ) {
        // A wrapping row rather than a fixed one: three labelled chips at the
        // largest font scale do not fit across 320 dp.
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            for (policy in InboxAutoAccept.entries) {
                FilterChip(
                    selected = state.policy == policy,
                    onClick = { actions.setPolicy(policy) },
                    label = { Text(policyLabel(policy)) },
                    modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
                )
            }
        }
        // The CHOSEN policy's meaning, never folded: it is what this device will
        // do with somebody else's files.
        Text(policyHelp(state.policy), style = MaterialTheme.typography.bodyMedium)
    }
}

@Composable
private fun policyLabel(policy: InboxAutoAccept): String = stringResource(
    when (policy) {
        InboxAutoAccept.OFF -> R.string.inbox_policy_off
        InboxAutoAccept.ASK -> R.string.inbox_policy_ask
        InboxAutoAccept.AUTO -> R.string.inbox_policy_auto
    },
)

@Composable
private fun policyHelp(policy: InboxAutoAccept): String = stringResource(
    when (policy) {
        InboxAutoAccept.OFF -> R.string.inbox_policy_off_help
        InboxAutoAccept.ASK -> R.string.inbox_policy_ask_help
        InboxAutoAccept.AUTO -> R.string.inbox_policy_auto_help
    },
)

@Composable
private fun receivingText(receiving: InboxReceiving): String = stringResource(
    when (receiving) {
        InboxReceiving.OFF -> R.string.inbox_state_off
        InboxReceiving.STOPPED -> R.string.inbox_state_stopped
        InboxReceiving.LISTENING -> R.string.inbox_state_listening
        InboxReceiving.RECEIVING -> R.string.inbox_state_receiving
        InboxReceiving.UNAVAILABLE -> R.string.inbox_state_unavailable
    },
)

@Composable
private fun directoryText(problem: InboxDirectoryState.Unavailable.Problem): String = stringResource(
    when (problem) {
        InboxDirectoryState.Unavailable.Problem.NOT_A_DIRECTORY -> R.string.inbox_directory_blocked
        InboxDirectoryState.Unavailable.Problem.DISK_FULL -> R.string.inbox_directory_full
        InboxDirectoryState.Unavailable.Problem.PERMISSION_DENIED -> R.string.inbox_directory_denied
    },
)

// ── key health ──────────────────────────────────────────────────────────────

@Composable
private fun KeyHealthCard(
    health: InboxKeyHealth,
    repairing: Boolean,
    actions: InboxActions,
) {
    var confirming by remember { mutableStateOf(false) }
    SectionCard(title = stringResource(R.string.inbox_key_title)) {
        run {
            Text(keyHealthText(health), style = MaterialTheme.typography.bodyMedium)
            // No repair is offered for an ambiguous remote history: choosing one
            // of two active keys would mean this build naming an identity the
            // protocol never named.
            val repairable = health is InboxKeyHealth.NeedsRepair &&
                health.reason != InboxKeyHealth.NeedsRepair.Reason.REMOTE_KEY_AMBIGUOUS
            if (repairing) {
                LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                Text(
                    stringResource(R.string.inbox_key_repairing),
                    style = MaterialTheme.typography.bodySmall,
                )
            } else if (repairable) {
                PrimaryAction(
                    label = stringResource(R.string.inbox_key_repair_action),
                    onClick = { confirming = true },
                )
            }
        }
    }
    if (confirming) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text(stringResource(R.string.inbox_key_repair_confirm_title)) },
            // What it COSTS, stated before it happens: anything already queued
            // to the old key stays sealed to it and cannot be opened here.
            text = { Text(stringResource(R.string.inbox_key_repair_confirm_body)) },
            confirmButton = {
                TextButton(onClick = { confirming = false; actions.repairKey() }) {
                    Text(stringResource(R.string.inbox_key_repair_confirm_action))
                }
            },
            dismissButton = {
                TextButton(onClick = { confirming = false }) {
                    Text(stringResource(R.string.inbox_cancel))
                }
            },
        )
    }
}

@Composable
private fun keyHealthText(health: InboxKeyHealth): String = when (health) {
    is InboxKeyHealth.Healthy -> stringResource(R.string.inbox_key_healthy)
    is InboxKeyHealth.RepairUnavailable -> stringResource(R.string.inbox_key_unavailable)
    is InboxKeyHealth.NeedsRepair -> stringResource(
        when (health.reason) {
            InboxKeyHealth.NeedsRepair.Reason.REMOTE_KEY_NOT_HELD -> R.string.inbox_key_not_held
            InboxKeyHealth.NeedsRepair.Reason.LOCAL_HISTORY_UNREADABLE -> R.string.inbox_key_unreadable
            InboxKeyHealth.NeedsRepair.Reason.LOCAL_BINDING_DISAGREES -> R.string.inbox_key_disagrees
            InboxKeyHealth.NeedsRepair.Reason.REMOTE_KEY_AMBIGUOUS -> R.string.inbox_key_ambiguous
        },
    )
}

// ── the ask queue ───────────────────────────────────────────────────────────

/** Tasks central is holding for a person on THIS device to answer. Nothing
 *  answers them automatically, which is the whole point of the `ask` policy. */
@Composable
private fun PendingCard(state: InboxModel.State, actions: InboxActions) {
    // ATTENTION, not plain: this is the one group on the surface asking the
    // user a question, and the brand-tinted container is what says so.
    SectionCard(title = stringResource(R.string.inbox_pending_title), tone = CardTone.ATTENTION) {
        state.awaitingAnswer.forEachIndexed { index, task ->
            // Central's own task id. Without it a task answered out of order
            // would hand its row's remembered state to the one that moved up.
            key(task.id) {
                if (index > 0) GroupDivider()
                val busy = task.id in state.answering
                Text(
                    stringResource(
                        R.string.inbox_pending_body,
                        deviceLabel(state, task.sourceDeviceId),
                        bytes(task.ciphertextBytes),
                    ),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSecondaryContainer,
                )
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Button(
                        onClick = { actions.respond(task.id, true) },
                        enabled = !busy,
                        modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
                    ) { Text(stringResource(R.string.inbox_pending_accept)) }
                    OutlinedButton(
                        onClick = { actions.respond(task.id, false) },
                        enabled = !busy,
                        colors = accentOutlinedColors(),
                        modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
                    ) { Text(stringResource(R.string.inbox_pending_decline)) }
                }
            }
        }
    }
}

// ── devices and sending ─────────────────────────────────────────────────────

@Composable
private fun DevicesCard(state: InboxModel.State, actions: InboxActions) {
    // A device id, which is central's own identifier and carries no content —
    // safe across a recreation, unlike anything the user has typed.
    var selectedId by rememberSaveable { mutableStateOf<String?>(null) }
    val selected = state.devices.firstOrNull { it.deviceId == selectedId }

    SectionCard(title = stringResource(R.string.inbox_devices_title)) {
        if (state.devices.isEmpty() && state.blockedDevices.isEmpty()) {
            Text(
                stringResource(R.string.inbox_devices_empty),
                style = MaterialTheme.typography.bodyMedium,
            )
        }
        Column {
            state.devices.forEachIndexed { index, target ->
                key(target.deviceId) {
                    if (index > 0) GroupDivider()
                    DeviceRow(target, target.deviceId == selectedId) {
                        selectedId = if (target.deviceId == selectedId) null else target.deviceId
                    }
                }
            }
        }
        if (state.blockedDevices.isNotEmpty()) {
            Text(
                stringResource(R.string.inbox_devices_blocked_title),
                style = MaterialTheme.typography.labelLarge,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Column {
                state.blockedDevices.forEachIndexed { index, (row, block) ->
                    key(row.id) {
                        if (index > 0) GroupDivider()
                        BlockedRow(row, block)
                    }
                }
            }
        }
    }
    selected?.let { SendCard(state, it, actions) }
}

/**
 * One sendable device, chosen by tapping the row.
 *
 * A row rather than a chip per device: a column of chips is the repetitive
 * container this layout exists to remove, and a full-width row is also the
 * larger target. Selection is the tinted container and the semantics
 * `selectable` carries; caveats stay inside the row, because a send that will
 * not land unattended has to say so before the file is encrypted and uploaded.
 */
@Composable
private fun DeviceRow(target: InboxSendTarget, selected: Boolean, onClick: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    GroupRow(
        modifier = Modifier
            .selectable(selected = selected, role = Role.RadioButton, onClick = onClick)
            .background(if (selected) scheme.secondaryContainer else Color.Transparent)
            .padding(horizontal = Metrics.tight),
        label = target.name,
        // Resolved before joining: `joinToString`'s transform is a nullable
        // function type and therefore not inlined, so a @Composable lookup
        // cannot run inside it.
        secondary = target.availability.caveats
            .map { caveatText(it) }
            .joinToString("\n")
            .ifBlank { null },
    )
}

@Composable
private fun caveatText(caveat: InboxTargetCaveat): String = stringResource(
    when (caveat) {
        InboxTargetCaveat.NEEDS_APPROVAL -> R.string.inbox_caveat_approval
        InboxTargetCaveat.DIRECTORY_NOT_READY -> R.string.inbox_caveat_directory
        InboxTargetCaveat.QUEUED_UNTIL_ONLINE -> R.string.inbox_caveat_offline
    },
)

/** Shown with its reason rather than hidden: each block has a different remedy,
 *  and a picker that silently omitted a device leaves the user hunting for it. */
@Composable
private fun BlockedRow(row: InboxDeviceRow, block: InboxTargetBlock) {
    GroupRow(label = row.name, secondary = blockText(block))
}

@Composable
private fun blockText(block: InboxTargetBlock): String = stringResource(
    when (block) {
        InboxTargetBlock.UNUSABLE_IDENTIFIER -> R.string.inbox_block_identifier
        InboxTargetBlock.NOT_ENROLLED -> R.string.inbox_block_not_enrolled
        InboxTargetBlock.REVOKED -> R.string.inbox_block_revoked
        InboxTargetBlock.CANNOT_RECEIVE -> R.string.inbox_block_cannot_receive
        InboxTargetBlock.UNSUPPORTED_CAPABILITY -> R.string.inbox_block_capability
        InboxTargetBlock.UNSUPPORTED_KEY -> R.string.inbox_block_key
        InboxTargetBlock.RECEIVE_OFF -> R.string.inbox_block_receive_off
    },
)

@Composable
private fun SendCard(state: InboxModel.State, target: InboxSendTarget, actions: InboxActions) {
    // MEMORY ONLY. A draft message is the user's own content, and
    // `rememberSaveable` would put it in a Bundle the system may persist.
    var message by remember(state.authority, target.deviceId) { mutableStateOf("") }

    SectionCard(title = stringResource(R.string.inbox_send_to, target.name)) {
        run {
            // The one filled action in this group: choosing what to send is
            // what the group is for.
            PrimaryAction(
                label = stringResource(R.string.inbox_send_choose_files),
                onClick = { actions.chooseFiles(target) },
            )

            if (target.deviceId in state.textCapableDevices) {
                OutlinedTextField(
                    value = message,
                    onValueChange = { message = it },
                    label = { Text(stringResource(R.string.inbox_send_message_label)) },
                    colors = accentFieldColors(),
                    modifier = Modifier.fillMaxWidth().testTag("inbox-send-text-input"),
                )
                SecondaryAction(
                    label = stringResource(R.string.inbox_send_message),
                    onClick = { actions.sendText(target, message); message = "" },
                    enabled = message.isNotBlank(),
                )
            } else {
                Text(
                    stringResource(R.string.inbox_send_no_text),
                    style = MaterialTheme.typography.bodySmall,
                )
            }
        }
    }
}

// ── outgoing jobs ───────────────────────────────────────────────────────────

/**
 * What is staged or in flight.
 *
 * No percentage anywhere, deliberately: the upload reports none, and a bar this
 * screen invented would be a number about the user's transfer that nothing
 * measured. An indeterminate indicator says "working" and claims nothing else.
 */
@Composable
private fun SendsCard(state: InboxModel.State, actions: InboxActions) {
    // The job id, not the row: the list is republished while the dialog is up,
    // and the confirmation must describe the job as it is NOW.
    var discardingId by rememberSaveable { mutableStateOf<String?>(null) }
    SectionCard(title = stringResource(R.string.inbox_sending_title)) {
        state.sends.forEachIndexed { index, send ->
            // The job id: a cancel or a delivery removing one row must not hand
            // its state to whichever job took its place.
            key(send.jobId) {
                if (index > 0) GroupDivider()
                Text(
                    stringResource(
                        R.string.inbox_sending_to,
                        deviceLabel(state, send.targetDeviceId),
                    ),
                    style = MaterialTheme.typography.bodyMedium,
                )
                Text(sendSummary(send), style = MaterialTheme.typography.bodySmall)
                Text(
                    sendPhaseText(send),
                    style = MaterialTheme.typography.bodyMedium,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                )
                if (send.phase == InboxSendStatus.Phase.SENDING) {
                    LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                }
                // "It did not send" is a claim this app cannot make about an
                // ambiguous outcome. Which unknown it is decides what to say
                // next: an unresolved CREATE is converged by central, so the
                // same request is safe to repeat, while an unresolved single-
                // shot upload has no identity to converge on and a repeat is a
                // separate upload that answers nothing. Telling the user to try
                // again there would be advice that cannot work.
                sendUncertaintyNoteRes(send)?.let { note ->
                    Text(
                        stringResource(note),
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
                // Every row's controls read the same word, so each one is SPOKEN
                // with the device and what it carries — otherwise TalkBack
                // offers a column of identical "Remove" buttons, one of which
                // deletes the only local copy of the wrong delivery.
                val target = deviceLabel(state, send.targetDeviceId)
                val summary = sendSummary(send)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (control in sendControls(send)) {
                        val label = stringResource(control.labelRes)
                        val spoken = stringResource(
                            R.string.inbox_sending_control_spoken, label, target, summary,
                        )
                        val modifier = Modifier
                            .defaultMinSize(minHeight = Metrics.touch)
                            .testTag(sendControlTag(control, send.jobId))
                            .semantics { contentDescription = spoken }
                        when (control) {
                            SendControl.STOP -> OutlinedButton(
                                onClick = { actions.cancelSend(send.jobId) },
                                colors = accentOutlinedColors(),
                                modifier = modifier,
                            ) { Text(label) }
                            SendControl.SEND, SendControl.RETRY -> OutlinedButton(
                                onClick = { actions.send(send.jobId) },
                                colors = accentOutlinedColors(),
                                modifier = modifier,
                            ) { Text(label) }
                            SendControl.REMOVE, SendControl.CANCEL_DELIVERY -> TextButton(
                                onClick = { discardingId = send.jobId },
                                modifier = modifier,
                            ) { Text(label) }
                        }
                    }
                }
                if (send.discardRefused) {
                    Text(
                        stringResource(R.string.inbox_sending_discard_refused),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    )
                }
            }
        }
    }

    // Gone from the list (sent, settled, already discarded): nothing to confirm.
    state.sends.firstOrNull { it.jobId == discardingId }
        ?.takeIf { it.phase != InboxSendStatus.Phase.DELIVERED || it.offersCancelDelivery }
        ?.let { send ->
        val delivered = send.phase == InboxSendStatus.Phase.DELIVERED
        AlertDialog(
            onDismissRequest = { discardingId = null },
            title = {
                Text(
                    stringResource(
                        if (delivered) R.string.inbox_sending_cancel_delivery_title
                        else R.string.inbox_sending_discard_title,
                    ),
                )
            },
            // Four different truths, so four bodies: see [sendDiscardBodyRes].
            text = {
                Text(
                    stringResource(sendDiscardBodyRes(send)),
                )
            },
            confirmButton = {
                TextButton(
                    onClick = { discardingId = null; actions.discardSend(send.jobId) },
                    modifier = Modifier.testTag("inbox-send-discard-confirm"),
                ) {
                    Text(
                        stringResource(
                            if (delivered) R.string.inbox_sending_cancel_delivery
                            else R.string.inbox_sending_discard,
                        ),
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = { discardingId = null }) {
                    Text(stringResource(R.string.inbox_sending_discard_keep))
                }
            },
        )
    }
}

/**
 * One control an Outgoing row can offer, with its visible word and test tag.
 *
 * SEND and RETRY are the same action with different truths: a staged job has
 * never been attempted, so "Send"; a stopped one is being attempted again, so
 * "Try again" — the word RelayiumKit's `InboxSendPresentation.label` uses.
 * REMOVE and CANCEL_DELIVERY share one tag because they open the same
 * confirmation and only one of them is ever offered.
 */
internal enum class SendControl(val labelRes: Int, val tag: String) {
    STOP(R.string.inbox_sending_cancel, "inbox-send-stop"),
    SEND(R.string.inbox_sending_send, "inbox-send-send"),
    RETRY(R.string.inbox_sending_retry, "inbox-send-retry"),
    REMOVE(R.string.inbox_sending_discard, "inbox-send-discard"),
    CANCEL_DELIVERY(R.string.inbox_sending_cancel_delivery, "inbox-send-discard"),
}

internal fun sendControlTag(control: SendControl, jobId: String): String = "${control.tag}-$jobId"

/**
 * What one Outgoing row offers, in order. A local plan always gets a way out.
 * A server delivery gets Cancel only before the receiver owns a live claim;
 * once receiving/verifying, central would refuse it.
 */
internal fun sendControls(send: InboxSendStatus): List<SendControl> = buildList {
    when {
        send.phase == InboxSendStatus.Phase.SENDING -> add(SendControl.STOP)
        send.offersRetry ->
            add(if (send.phase == InboxSendStatus.Phase.STAGED) SendControl.SEND else SendControl.RETRY)
    }
    when {
        send.phase != InboxSendStatus.Phase.DELIVERED -> add(SendControl.REMOVE)
        send.offersCancelDelivery -> add(SendControl.CANCEL_DELIVERY)
    }
}

/**
 * The note under a row whose outcome is not settled, or null.
 *
 * Three unknowns, three texts. An unresolved single-shot upload cannot be
 * answered by repeating it. An unsettled upload (publish attempted, no object
 * id) may be held by the server, but no create was ever sent, so nothing can
 * have been delivered — telling the user it "may have reached the other
 * device" would be false. Only the remaining ambiguity (a create whose answer
 * was lost) may have delivered.
 */
internal fun sendUncertaintyNoteRes(send: InboxSendStatus): Int? = when {
    send.uploadUnknown -> R.string.inbox_sending_upload_unknown
    send.uploadUnsettled -> R.string.inbox_sending_upload_unsettled
    send.ambiguous -> R.string.inbox_sending_ambiguous
    else -> null
}

/**
 * The discard confirmation body. A delivery that exists is cancelled at
 * relayium.com first; an unsettled upload delivered nothing but gives up its
 * recovery; one that MAY exist cannot be named, so it may still arrive;
 * otherwise nothing was created and only whatever was already uploaded is left
 * for the server to drop.
 */
internal fun sendDiscardBodyRes(send: InboxSendStatus): Int = when {
    send.phase == InboxSendStatus.Phase.DELIVERED -> R.string.inbox_sending_cancel_delivery_body
    send.uploadUnsettled -> R.string.inbox_sending_discard_unsettled_body
    send.ambiguous -> R.string.inbox_sending_discard_unknown_body
    else -> R.string.inbox_sending_discard_body
}

@Composable
private fun sendSummary(send: InboxSendStatus): String =
    if (send.kind == InboxManifestKind.TEXT) {
        stringResource(R.string.inbox_entry_message, bytes(send.totalBytes))
    } else {
        pluralStringResource(R.plurals.inbox_entry_files, send.names.size, send.names.size) +
            " · " + bytes(send.totalBytes)
    }

@Composable
private fun sendPhaseText(send: InboxSendStatus): String = when (send.phase) {
    InboxSendStatus.Phase.STAGED -> stringResource(R.string.inbox_sending_staged)
    InboxSendStatus.Phase.SENDING -> stringResource(R.string.inbox_sending_active)
    InboxSendStatus.Phase.DELIVERED ->
        stringResource(deliveryStateText(send.taskState, send.taskError))
    InboxSendStatus.Phase.STOPPED -> send.stop?.let { stringResource(stopText(it)) }
        ?: stringResource(R.string.inbox_sending_stopped)
}

/** The same closed sender vocabulary used by RelayiumKit's InboxSendPresentation. */
internal fun deliveryStateText(
    state: InboxTaskState?,
    error: InboxTaskErrorCode = InboxTaskErrorCode.Device(InboxDeviceErrorCode.NONE),
): Int = when {
    error == InboxTaskErrorCode.Device(InboxDeviceErrorCode.USER_DECLINED) ->
        R.string.inbox_sending_declined
    else -> when (state) {
        null -> R.string.inbox_sending_unknown
        InboxTaskState.QUEUED -> R.string.inbox_sending_queued
        InboxTaskState.NOTIFIED -> R.string.inbox_sending_notified
        InboxTaskState.ATTENTION_REQUIRED -> R.string.inbox_sending_awaiting_approval
        InboxTaskState.DOWNLOADING -> R.string.inbox_sending_receiving
        InboxTaskState.VERIFYING -> R.string.inbox_sending_verifying
        InboxTaskState.SAVED -> R.string.inbox_sending_saved
        InboxTaskState.REVOKED -> R.string.inbox_sending_declined
        InboxTaskState.FAILED_RETRYABLE -> R.string.inbox_sending_failed_retryable
        InboxTaskState.EXPIRED, InboxTaskState.FAILED_TERMINAL ->
            R.string.inbox_sending_failed_terminal
    }
}

private fun stopText(reason: InboxSendCoordinator.Result.Reason): Int = when (reason) {
    InboxSendCoordinator.Result.Reason.TARGET_INELIGIBLE -> R.string.inbox_stop_ineligible
    InboxSendCoordinator.Result.Reason.STALE_TARGET_KEY -> R.string.inbox_stop_stale_key
    InboxSendCoordinator.Result.Reason.IDEMPOTENCY_CONFLICT -> R.string.inbox_stop_conflict
    InboxSendCoordinator.Result.Reason.OBJECT_ALREADY_BOUND -> R.string.inbox_stop_bound
    InboxSendCoordinator.Result.Reason.QUEUE_FULL -> R.string.inbox_stop_queue_full
    InboxSendCoordinator.Result.Reason.TRANSPORT -> R.string.inbox_stop_transport
    InboxSendCoordinator.Result.Reason.STORAGE -> R.string.inbox_stop_storage
    InboxSendCoordinator.Result.Reason.UPLOAD_NOT_COMPLETED -> R.string.inbox_stop_upload_not_completed
    InboxSendCoordinator.Result.Reason.UPLOAD_NO_LONGER_STORED -> R.string.inbox_stop_upload_no_longer_stored
}

// ── history ─────────────────────────────────────────────────────────────────

private const val HISTORY_RESULT_PAGE_SIZE = 20

@Composable
private fun HistoryCard(state: InboxModel.State, actions: InboxActions) {
    // A peer device id: central's identifier, no content in it.
    var openPeer by rememberSaveable { mutableStateOf<String?>(null) }
    var query by remember { mutableStateOf("") }
    var visibleCount by remember(query) { mutableStateOf(HISTORY_RESULT_PAGE_SIZE) }
    var focused by remember { mutableStateOf<String?>(null) }
    val conversation = state.conversations.firstOrNull { it.peerDeviceId == openPeer }

    // Where received files and messages actually live is a standing fact about
    // everything in this group, and it is never folded away.
    SectionCard(
        title = stringResource(R.string.inbox_history_title),
        footnote = stringResource(R.string.inbox_storage_note),
    ) {
        if (conversation != null) {
            ConversationDetail(state, conversation, actions, focused) { openPeer = null; focused = null }
        } else {
            OutlinedTextField(value = query, onValueChange = { query = it }, singleLine = true,
                label = { Text(stringResource(R.string.inbox_search_history)) }, modifier = Modifier.fillMaxWidth())
            if (query.isNotBlank()) {
                val labels = state.conversations.associate { it.peerDeviceId to deviceLabel(state, it.peerDeviceId) }
                val hits by produceState<List<Pair<InboxConversationEntry, String>>?>(null, query, state.conversations, labels) {
                    value = null
                    kotlinx.coroutines.delay(180)
                    val term = query.trim()
                    val found = mutableListOf<Pair<InboxConversationEntry, String>>()
                    for (peer in state.conversations) {
                        for (entry in peer.entries) {
                            kotlinx.coroutines.yield()
                            val fields = if (entry.kind == InboxConversationEntry.Kind.MESSAGE)
                                listOfNotNull(actions.loadMessage(entry)) else entry.names
                            val match = fields.firstOrNull { it.contains(term, ignoreCase = true) }
                            if (match == null && labels[peer.peerDeviceId]?.contains(term, ignoreCase = true) != true) continue
                            val text = match ?: fields.firstOrNull().orEmpty()
                            found += entry to text.drop((text.indexOf(term, ignoreCase = true) - 25).coerceAtLeast(0)).take(120)
                        }
                    }
                    value = found.sortedByDescending { it.first.at }
                }
                if (hits?.isEmpty() == true) Text(stringResource(R.string.inbox_search_empty))
                hits.orEmpty().take(visibleCount).forEach { (entry, snippet) ->
                    TextButton(onClick = { focused = entry.id; openPeer = entry.peerDeviceId }) {
                        Text("${labels[entry.peerDeviceId]} · $snippet")
                    }
                }
                if (hits.orEmpty().size > visibleCount) {
                    TextButton(onClick = { visibleCount += HISTORY_RESULT_PAGE_SIZE }) {
                        Text(stringResource(R.string.inbox_search_more))
                    }
                }
            }
            if (state.conversations.isEmpty()) {
                Text(
                    stringResource(R.string.inbox_history_empty),
                    style = MaterialTheme.typography.bodyMedium,
                )
            }
            Column {
                state.conversations.forEachIndexed { index, item ->
                    key(item.peerDeviceId) {
                        if (index > 0) GroupDivider()
                        ConversationRow(state, item) { openPeer = item.peerDeviceId }
                    }
                }
            }
        }
    }
}

@Composable
private fun ConversationRow(
    state: InboxModel.State,
    conversation: InboxConversation,
    onOpen: () -> Unit,
) {
    GroupRow(
        label = deviceLabel(state, conversation.peerDeviceId),
        secondary = if (conversation.unreadCount > 0) {
            pluralStringResource(
                R.plurals.inbox_history_unread,
                conversation.unreadCount,
                conversation.unreadCount,
            )
        } else {
            null
        },
        trailing = {
            OutlinedButton(
                onClick = onOpen,
                colors = accentOutlinedColors(),
                modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
            ) { Text(stringResource(R.string.inbox_history_open)) }
        },
    )
}

@Composable
private fun ConversationDetail(
    state: InboxModel.State,
    conversation: InboxConversation,
    actions: InboxActions,
    focused: String?,
    onBack: () -> Unit,
) {
    // Exactly the entries the user was SHOWN, captured when the detail opened.
    // Anything that arrives while it is open was never on screen, and marking it
    // read would hide a delivery nobody saw.
    val observed = remember(conversation.peerDeviceId) {
        conversation.entries.filter { it.isUnread }.map { it.id }.toSet()
    }
    LaunchedEffect(conversation.peerDeviceId) {
        if (observed.isNotEmpty()) actions.markRead(observed)
    }
    var deleting by remember { mutableStateOf<InboxConversationEntry?>(null) }

    Column(verticalArrangement = Arrangement.spacedBy(Metrics.cardGap)) {
        GroupRow(
            label = deviceLabel(state, conversation.peerDeviceId),
            trailing = {
                OutlinedButton(
                    onClick = onBack,
                    colors = accentOutlinedColors(),
                    modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
                ) { Text(stringResource(R.string.inbox_detail_back)) }
            },
        )
        conversation.entries.forEach { entry ->
            // The entry id, which is also what scopes this row's test tag.
            key(entry.id) {
                GroupDivider()
                val requester = remember { BringIntoViewRequester() }
                val located = focused == entry.id
                Column(Modifier.bringIntoViewRequester(requester).background(
                    if (located) MaterialTheme.colorScheme.secondaryContainer else Color.Transparent
                )) { EntryRow(state, entry, actions, located) { deleting = entry } }
                LaunchedEffect(located) {
                    if (located) {
                        androidx.compose.runtime.withFrameNanos { }
                        requester.bringIntoView()
                    }
                }
            }
        }
    }

    deleting?.let { entry ->
        AlertDialog(
            onDismissRequest = { deleting = null },
            title = { Text(stringResource(R.string.inbox_delete_title)) },
            // Local, and stated as local: this removes a row from THIS device's
            // history. It cancels nothing and clears nobody's inbox.
            text = { Text(stringResource(R.string.inbox_delete_body)) },
            confirmButton = {
                TextButton(onClick = { deleting = null; actions.delete(setOf(entry.id)) }) {
                    Text(stringResource(R.string.inbox_delete_action))
                }
            },
            dismissButton = {
                TextButton(onClick = { deleting = null }) {
                    Text(stringResource(R.string.inbox_cancel))
                }
            },
        )
    }
}

@Composable
private fun EntryRow(
    state: InboxModel.State,
    entry: InboxConversationEntry,
    actions: InboxActions,
    located: Boolean,
    onDelete: () -> Unit,
) {
    Column(
        // Scopes an instrumented assertion to ONE entry. A history screen shows
        // many rows with the same labels and buttons, so a match by text alone
        // finds whichever came first, not the one under test.
        modifier = Modifier.testTag("inboxEntry:${entry.id}"),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(
            stringResource(
                if (entry.direction == InboxConversationEntry.Direction.RECEIVED) {
                    R.string.inbox_entry_received
                } else {
                    R.string.inbox_entry_sent
                },
            ),
            style = MaterialTheme.typography.labelLarge,
        )
        if (entry.kind == InboxConversationEntry.Kind.MESSAGE) {
            MessageBody(state, entry, actions, located)
        } else {
            Text(
                pluralStringResource(R.plurals.inbox_entry_files, entry.names.size, entry.names.size),
                style = MaterialTheme.typography.bodyMedium,
            )
            // The user's own names, and this is the one place they belong.
            for (name in entry.names) {
                Text(name, style = MaterialTheme.typography.bodySmall)
            }
        }
        Text(bytes(entry.byteCount), style = MaterialTheme.typography.bodySmall)
        entry.sentState?.let {
            Text(sentStateText(it), style = MaterialTheme.typography.bodySmall)
        }

        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            // Only for an entry that actually published files, and only when the
            // host wired a handler. Everything else would be a control that
            // cannot act.
            val hasFiles = entry.directory != null &&
                entry.kind == InboxConversationEntry.Kind.FILES
            if (hasFiles) {
                actions.open?.let {
                    OutlinedButton(
                        onClick = { it(entry) },
                        colors = accentOutlinedColors(),
                        modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
                    ) { Text(stringResource(R.string.inbox_action_open)) }
                }
                actions.export?.let {
                    OutlinedButton(
                        onClick = { it(entry) },
                        colors = accentOutlinedColors(),
                        modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
                    ) { Text(stringResource(R.string.inbox_action_export)) }
                }
                actions.share?.let {
                    OutlinedButton(
                        onClick = { it(entry) },
                        colors = accentOutlinedColors(),
                        modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
                    ) { Text(stringResource(R.string.inbox_action_share)) }
                }
            }
            OutlinedButton(
                onClick = onDelete,
                colors = accentOutlinedColors(),
                modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
            ) { Text(stringResource(R.string.inbox_delete_action)) }
        }
    }
}

/**
 * A message's own text, read on demand, in either direction.
 *
 * The body is never part of the published state and never reaches saved
 * instance state: it is fetched when the row composes and dropped when it
 * leaves. A sent body comes from the record written when the message was
 * staged, so this device's own history shows what was actually written rather
 * than a byte count.
 *
 * The load is keyed on the AUTHORITY as well as the entry, because a task or
 * job id is unique within an account and not across them: an account switch
 * while a read is in flight must produce a fresh load, not the previous
 * account's message under a repeated id.
 */
@Composable
private fun MessageBody(
    state: InboxModel.State,
    entry: InboxConversationEntry,
    actions: InboxActions,
    located: Boolean,
) {
    // A holder rather than a bare nullable, because "still loading" and "the
    // body is not here" are different facts with different copy — and a screen
    // that showed the first forever would be lying about a message the user
    // deleted.
    val loaded by produceState<LoadedText?>(initialValue = null, state.authority, entry.id) {
        value = null
        value = LoadedText(actions.loadMessage(entry))
    }
    val clipboard = LocalClipboardManager.current
    val body = loaded?.text
    if (loaded == null) {
        Text(
            stringResource(R.string.inbox_entry_message_loading),
            style = MaterialTheme.typography.bodyMedium,
        )
        return
    }
    if (body == null) {
        Text(
            stringResource(R.string.inbox_entry_message_unavailable),
            style = MaterialTheme.typography.bodyMedium,
        )
        return
    }
    val preview = remember(body) { collapsedMessagePreview(body) }
    var expanded by remember(state.authority, entry.id, located) { mutableStateOf(located) }
    FlowRow(horizontalArrangement = Arrangement.spacedBy(Metrics.tight)) {
        OutlinedButton(
            onClick = { clipboard.setText(AnnotatedString(body)) },
            colors = accentOutlinedColors(),
            modifier = Modifier.defaultMinSize(minHeight = Metrics.touch)
                .testTag("inbox-entry-copy-top:${entry.id}"),
        ) { Text(stringResource(R.string.inbox_action_copy)) }
        if (preview != null && expanded) {
            MessageDisclosureButton(entry.id, true, "top") { expanded = false }
        }
    }
    SelectionContainer {
        Text(
            if (expanded) body else preview ?: body,
            style = MaterialTheme.typography.bodyMedium,
            modifier = Modifier.testTag("inbox-entry-message-body:${entry.id}"),
        )
    }
    FlowRow(horizontalArrangement = Arrangement.spacedBy(Metrics.tight)) {
        if (preview != null) {
            MessageDisclosureButton(entry.id, expanded, "bottom") { expanded = !expanded }
        }
        if (preview == null || expanded) {
            OutlinedButton(
                onClick = { clipboard.setText(AnnotatedString(body)) },
                colors = accentOutlinedColors(),
                modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
            ) { Text(stringResource(R.string.inbox_action_copy)) }
        }
    }
}

@Composable
private fun MessageDisclosureButton(id: String, expanded: Boolean, placement: String, onClick: () -> Unit) {
    OutlinedButton(
        onClick = onClick,
        colors = accentOutlinedColors(),
        modifier = Modifier.defaultMinSize(minHeight = Metrics.touch)
            .testTag("inbox-entry-text-disclosure-$placement:$id"),
    ) {
        Text(stringResource(if (expanded) R.string.inbox_message_collapse else R.string.inbox_message_expand))
    }
}

/** One resolved body, so absence is representable. */
private class LoadedText(val text: String?)

@Composable
private fun sentStateText(state: InboxConversationEntry.SentState): String = stringResource(
    when (state) {
        InboxConversationEntry.SentState.STAGED -> R.string.inbox_sent_staged
        InboxConversationEntry.SentState.SENDING -> R.string.inbox_sent_sending
        InboxConversationEntry.SentState.CREATED -> R.string.inbox_sent_created
        InboxConversationEntry.SentState.SAVED -> R.string.inbox_sent_saved
        InboxConversationEntry.SentState.STOPPED -> R.string.inbox_sent_stopped
    },
)

// ── labels ──────────────────────────────────────────────────────────────────

/**
 * A peer's name when this account can still see the device, and an honest
 * "unknown device" when it cannot.
 *
 * A device removed from the account still has history, and printing its raw id
 * there would be a 32-character string that tells the user nothing.
 */
@Composable
private fun deviceLabel(state: InboxModel.State, deviceId: String): String {
    state.devices.firstOrNull { it.deviceId == deviceId }?.let { return it.name }
    state.blockedDevices.firstOrNull { it.first.id == deviceId }?.let { return it.first.name }
    return stringResource(R.string.inbox_unknown_device)
}

/** Sizes as the rest of the app renders them: a decimal unit the platform's own
 *  file surfaces use, never a fabricated precision. */
@Composable
private fun bytes(count: Long): String = when {
    count >= 1_000_000_000L -> stringResource(R.string.inbox_bytes_gb, "%.1f".format(count / 1e9))
    count >= 1_000_000L -> stringResource(R.string.inbox_bytes_mb, "%.1f".format(count / 1e6))
    count >= 1_000L -> stringResource(R.string.inbox_bytes_kb, "%.1f".format(count / 1e3))
    else -> stringResource(R.string.inbox_bytes, count.toString())
}
