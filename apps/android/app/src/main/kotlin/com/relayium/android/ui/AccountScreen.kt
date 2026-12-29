package com.relayium.android.ui

import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import com.relayium.android.cloud.CloudDownloadModel.State as CollectionState
import com.relayium.android.cloud.CollectionAccess
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import kotlinx.coroutines.launch
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.core.net.toUri
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.relayium.android.R
import com.relayium.android.TransferViewModel
import com.relayium.android.account.AccountDevice
import com.relayium.android.account.AccountFailure
import com.relayium.android.account.AccountState
import com.relayium.android.account.BrowserLoginModel
import com.relayium.android.account.DevicesState
import com.relayium.android.account.RequestState

/**
 * The account surface: who is signed in, what the server says they may use, and
 * which credentials exist on this account.
 *
 * ## What it deliberately does not contain
 *
 * No checkout, no subscription management, no plan change. Every number here is
 * one the server computed and this screen renders; the app makes no billing
 * request of any kind and offers no control that would start one. The plan card
 * is a statement of fact, not a call to action.
 *
 * ## Passwords
 *
 * The password field's text is ordinary composable state and is deliberately NOT
 * `rememberSaveable`: saved instance state is written outside this process, into
 * a bundle the system persists. A rotation therefore clears the field, which is
 * the correct trade — the alternative is a credential on disk for the
 * convenience of not retyping it.
 */
@Composable
internal fun AccountScreen(viewModel: TransferViewModel) {
    val state by viewModel.account.state.collectAsStateWithLifecycle()
    val note by viewModel.account.signOutNote.collectAsStateWithLifecycle()

    // NO restore is started here, deliberately.
    //
    // It used to be, and that tied the stored credential's restoration to the
    // user opening THIS tab: a cold start that stayed on any other destination
    // never left `Restoring`, so the Inbox never adopted and never received.
    // `TransferViewModel` now restores at construction, because the account is
    // app-wide state four destinations read rather than something this screen
    // owns. The explicit retry affordances below are unchanged — they are for a
    // restore that FAILED, which is a different thing from one never started.

    ScreenHeader(title = stringResource(R.string.account_title))

    if (note) {
        StatusCard(text = stringResource(R.string.account_signout_note), isError = true)
        TertiaryAction(
            label = stringResource(R.string.cleanup_dismiss),
            onClick = viewModel.account::dismissSignOutNote,
        )
    }

    when (val s = state) {
        is AccountState.Restoring -> Busy(R.string.account_restoring)
        is AccountState.SigningIn -> Busy(R.string.account_signing_in)
        is AccountState.Registering -> Busy(R.string.account_registering)
        is AccountState.SigningOut -> Busy(R.string.account_signing_out)

        is AccountState.SignedOut -> AccessForm(viewModel, rejection = null)
        is AccountState.Rejected -> AccessForm(viewModel, rejection = s.failure)

        is AccountState.CheckEmail -> CheckEmailCard(s.email, viewModel)
        is AccountState.PendingDeletion -> PendingDeletionCard(s.purgeAfter, viewModel)
        is AccountState.Ready -> ReadyCards(s, viewModel)

        is AccountState.Unavailable -> SectionCard {
            Text(
                text = stringResource(R.string.account_unavailable),
                style = MaterialTheme.typography.bodyMedium,
            )
            StatusCard(text = accountErrorMessage(s.failure), isError = true)
            PrimaryAction(
                label = stringResource(R.string.account_retry),
                onClick = viewModel.account::refresh,
            )
            TertiaryAction(
                label = stringResource(R.string.account_sign_out),
                onClick = viewModel::signOutAccount,
            )
        }

        // The credential MAY STILL BE LIVE on the server. Every account action
        // is withheld here on purpose: the account is in an unresolved state,
        // and offering anything but the retry would be acting on a session the
        // user has already asked to end.
        is AccountState.SignOutFailed -> SectionCard {
            StatusCard(text = stringResource(R.string.account_signout_failed), isError = true)
            Text(
                text = accountErrorMessage(s.failure),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            PrimaryAction(
                label = stringResource(R.string.account_signout_retry),
                onClick = viewModel.account::retrySignOut,
            )
        }

        is AccountState.CredentialUnreadable -> SectionCard {
            StatusCard(text = stringResource(R.string.account_unreadable), isError = true)
            PrimaryAction(
                label = stringResource(R.string.account_unreadable_discard),
                onClick = viewModel.account::discardUnreadableCredential,
            )
        }
    }
}

@Composable
private fun Busy(label: Int) {
    Row(
        modifier = Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite },
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        CircularProgressIndicator(Modifier.height(20.dp).width(20.dp), strokeWidth = 2.dp)
        Text(text = stringResource(label), style = MaterialTheme.typography.bodyMedium)
    }
}

// ── signed out ──────────────────────────────────────────────────────────────

/**
 * One form with two modes, plus the browser route.
 *
 * The mode is the FORM's state, not the session's: a rejected registration must
 * not silently drop the user back onto the sign-in half, and the fields that
 * produced the rejection are still the ones on screen.
 */
@Composable
private fun AccessForm(viewModel: TransferViewModel, rejection: AccountFailure?) {
    // The address and the mode are owned by the ViewModel, NOT by this
    // composable: this form is REMOVED from the composition while a sign-in is
    // in flight and a new one is put back for the rejection, so anything it
    // remembered — saveable or not — would be gone by the time the user reads
    // the error. See AccountAccessDraft.
    val draft by viewModel.accessDraft.value.collectAsStateWithLifecycle()
    val creating = draft.creating
    val email = draft.email
    // The password is the one thing that stays local, and it is cleared the
    // moment the request owns it. See the file comment.
    var password by remember { mutableStateOf("") }

    val browser by viewModel.browserLogin.state.collectAsStateWithLifecycle()
    val recovery by viewModel.account.recovery.collectAsStateWithLifecycle()

    // A browser approval is already trying to become this account. Offering the
    // password form beside it would let a user start a second route to the same
    // place and leave the first one running with nowhere to land — the sequence
    // that used to end with an abandoned approval signing them back in. The
    // session refuses that adoption on its own (see
    // AccountSession.adoptBearerOnOwner), and the form says so rather than
    // relying on the refusal being invisible.
    val browserBusy = browser is BrowserLoginModel.State.Starting ||
        browser is BrowserLoginModel.State.Waiting

    SectionCard(
        title = stringResource(
            if (creating) R.string.account_create_title else R.string.account_signin_title,
        ),
    ) {
        run {
            Text(
                text = stringResource(
                    if (creating) R.string.account_create_intro else R.string.account_signin_intro,
                ),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )

            rejection?.let {
                StatusCard(text = accountErrorMessage(it), isError = true)
            }

            OutlinedTextField(
                value = email,
                onValueChange = viewModel.accessDraft::setEmail,
                modifier = Modifier.fillMaxWidth(),
                label = { Text(stringResource(R.string.account_email_label)) },
                colors = accentFieldColors(),
                singleLine = true,
                keyboardOptions = KeyboardOptions(
                    keyboardType = KeyboardType.Email,
                    imeAction = ImeAction.Next,
                ),
            )
            if (creating) {
                OutlinedTextField(
                    value = draft.displayName,
                    onValueChange = viewModel.accessDraft::setDisplayName,
                    modifier = Modifier.fillMaxWidth(),
                    label = { Text(stringResource(R.string.account_name_label)) },
                    colors = accentFieldColors(),
                    supportingText = { Text(stringResource(R.string.account_name_optional)) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Next),
                )
            }
            OutlinedTextField(
                value = password,
                onValueChange = { password = it },
                modifier = Modifier.fillMaxWidth(),
                label = { Text(stringResource(R.string.account_password_label)) },
                colors = accentFieldColors(),
                singleLine = true,
                visualTransformation = PasswordVisualTransformation(),
                keyboardOptions = KeyboardOptions(
                    keyboardType = KeyboardType.Password,
                    imeAction = ImeAction.Done,
                ),
            )

            Button(
                onClick = {
                    if (creating) {
                        viewModel.account.register(email.trim(), password, draft.displayName.trim())
                    } else {
                        viewModel.account.signIn(email.trim(), password)
                    }
                    // The credential leaves this composable's memory as soon as
                    // the request owns it. It is not saved state and not a
                    // draft; there is nothing to come back to.
                    password = ""
                },
                enabled = !browserBusy && email.isNotBlank() && password.isNotEmpty(),
                modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = Metrics.action),
            ) {
                Text(
                    stringResource(
                        if (creating) R.string.account_create_action else R.string.account_signin_action,
                    ),
                )
            }

            TextButton(
                onClick = {
                    viewModel.accessDraft.setCreating(!creating)
                    password = ""
                    viewModel.account.backToSignIn()
                },
                enabled = !browserBusy,
                colors = ButtonDefaults.textButtonColors(
                    contentColor = MaterialTheme.colorScheme.secondary,
                ),
                modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = Metrics.touch),
            ) {
                Text(
                    stringResource(
                        if (creating) R.string.account_switch_to_signin
                        else R.string.account_switch_to_create,
                    ),
                )
            }

            if (browserBusy) {
                Text(
                    text = stringResource(R.string.account_browser_busy),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            if (!creating) {
                HorizontalDivider()
                // Recovery is a request from here and a completion in the
                // mailbox: the link opens the website's reset page, which owns
                // that flow. Nothing needs a browser to get UN-stuck, so there
                // is no dead end on a device without one.
                when (val r = recovery) {
                    is RequestState.Sending -> Busy(R.string.account_forgot_sending)
                    is RequestState.Requested -> InlineMessage(
                        text = stringResource(R.string.account_forgot_sent),
                        tone = MessageTone.DONE,
                        announce = true,
                    )
                    is RequestState.Failed ->
                        StatusCard(text = accountErrorMessage(r.failure), isError = true)
                    is RequestState.Idle -> Unit
                }
                TextButton(
                    onClick = { viewModel.account.requestPasswordReset(email.trim()) },
                    enabled = !browserBusy && email.isNotBlank() &&
                        recovery !is RequestState.Sending,
                    colors = ButtonDefaults.textButtonColors(
                        contentColor = MaterialTheme.colorScheme.secondary,
                    ),
                    modifier = Modifier.fillMaxWidth()
                        .defaultMinSize(minHeight = Metrics.touch),
                ) {
                    Text(stringResource(R.string.account_forgot_action))
                }
            }
        }
    }

    BrowserLoginCard(browser, viewModel)
}

/**
 * Approving this device in a browser.
 *
 * The reason this route exists is not convenience: accounts created with Sign in
 * with Apple or Google have no password at all, and this build ships no Google
 * SDK and no Play Services by design, so without it those accounts cannot sign
 * in on Android. The approval happens where the user is already signed in.
 *
 * The address is rendered as selectable text next to the button ALWAYS, not only
 * after a failed launch: it is the page that authorises a credential, so a user
 * is entitled to read where they are being sent before tapping, and a device
 * with no browser at all still has something it can act on.
 */
@Composable
private fun BrowserLoginCard(state: BrowserLoginModel.State, viewModel: TransferViewModel) {
    val context = LocalContext.current
    var noBrowser by rememberSaveable { mutableStateOf(false) }

    // The intro is this card's footnote rather than a fold: it names WHICH
    // accounts have to come this way and states the precondition — a browser
    // already signed in — so it is a routing instruction, not mechanism.
    SectionCard(
        title = stringResource(R.string.account_browser_title),
        footnote = stringResource(R.string.account_browser_intro),
    ) {
        run {
            when (state) {
                is BrowserLoginModel.State.Idle,
                is BrowserLoginModel.State.Failed,
                -> {
                    if (state is BrowserLoginModel.State.Failed) {
                        StatusCard(text = accountErrorMessage(state.failure), isError = true)
                    }
                    SecondaryAction(
                        label = stringResource(R.string.account_browser_action),
                        onClick = {
                            noBrowser = false
                            viewModel.beginBrowserLogin()
                        },
                    )
                }

                is BrowserLoginModel.State.Starting -> Busy(R.string.account_browser_starting)

                is BrowserLoginModel.State.Waiting -> {
                    Text(
                        text = stringResource(R.string.account_browser_code_hint),
                        style = MaterialTheme.typography.bodyMedium,
                    )
                    SelectionContainer {
                        Text(
                            text = state.userCode,
                            style = MaterialTheme.typography.headlineSmall,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    PrimaryAction(
                        label = stringResource(R.string.account_browser_open),
                        onClick = {
                            val opened = runCatching {
                                context.startActivity(
                                    Intent(Intent.ACTION_VIEW, state.approvalUrl.toUri()),
                                )
                            }.isSuccess
                            noBrowser = !opened
                        },
                    )
                    if (noBrowser) {
                        Text(
                            text = stringResource(R.string.update_no_browser),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.error,
                        )
                    }
                    SelectionContainer {
                        Text(
                            text = state.approvalUrl,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Row(
                        Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        CircularProgressIndicator(
                            Modifier.height(20.dp).width(20.dp),
                            strokeWidth = 2.dp,
                        )
                        Text(
                            text = stringResource(R.string.account_browser_waiting),
                            style = MaterialTheme.typography.bodyMedium,
                        )
                    }
                    SecondaryAction(
                        label = stringResource(R.string.files_cancel),
                        onClick = viewModel.browserLogin::cancel,
                    )
                }
            }
        }
    }
}

// ── verification / frozen ───────────────────────────────────────────────────

@Composable
private fun CheckEmailCard(email: String, viewModel: TransferViewModel) {
    val resend by viewModel.account.resend.collectAsStateWithLifecycle()

    SectionCard(title = stringResource(R.string.account_verify_title)) {
        run {
            Text(
                text = stringResource(R.string.account_verify_body, email),
                style = MaterialTheme.typography.bodyMedium,
            )
            when (val r = resend) {
                is RequestState.Sending -> Busy(R.string.account_verify_resending)
                // "Accepted", never "sent": the endpoint answers 200 whether it
                // mailed anything or swallowed the request under its throttle.
                is RequestState.Requested ->
                    StatusCard(text = stringResource(R.string.account_verify_resent), isError = false)
                is RequestState.Failed ->
                    StatusCard(text = accountErrorMessage(r.failure), isError = true)
                is RequestState.Idle -> Unit
            }
            PrimaryAction(
                label = stringResource(R.string.account_verify_resend),
                onClick = viewModel.account::resendVerification,
                enabled = resend !is RequestState.Sending,
            )
            TertiaryAction(
                label = stringResource(R.string.account_back_to_signin),
                onClick = viewModel::returnToSignInForm,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

/**
 * The account is inside its deletion grace period.
 *
 * The way out is the reactivation link that was emailed when the deletion was
 * requested. This app holds no token that could do it and shows none: the
 * server sends one beside this answer, and carrying it would put the single
 * value that can undo a deletion into a state object and onto a screen.
 */
@Composable
private fun PendingDeletionCard(purgeAfter: Long, viewModel: TransferViewModel) {
    SectionCard(title = stringResource(R.string.account_frozen_title)) {
        run {
            Text(
                text = stringResource(R.string.account_frozen_body, formatDate(purgeAfter)),
                style = MaterialTheme.typography.bodyMedium,
            )
            TertiaryAction(
                label = stringResource(R.string.account_back_to_signin),
                onClick = viewModel::returnToSignInForm,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

// ── signed in ───────────────────────────────────────────────────────────────

@Composable
private fun ReadyCards(ready: AccountState.Ready, viewModel: TransferViewModel) {
    val stale by viewModel.account.stale.collectAsStateWithLifecycle()

    // The typed address has served its purpose. Forgetting it here is what keeps
    // the next signed-out screen from opening on the previous session's account.
    LaunchedEffect(ready.user.id) { viewModel.accessDraft.clear() }

    SectionCard(title = stringResource(R.string.account_identity_title)) {
        Column {
            GroupRow(
                label = ready.user.email,
                secondary = ready.user.displayName.ifBlank { null },
            )
            if (ready.user.linkedMethods.isNotEmpty()) {
                GroupDivider()
                GroupRow(
                    label = stringResource(R.string.account_methods_label),
                    value = ready.user.linkedMethods.joinToString(", "),
                )
            }
        }
        // A session that is real now and will NOT survive a restart. Said
        // here rather than discovered on the next launch.
        if (!ready.persisted) {
            StatusCard(text = stringResource(R.string.account_not_persisted), isError = true)
        }
        if (stale) {
            StatusCard(text = stringResource(R.string.account_stale), isError = false)
        }
        // Both outlined: neither refreshing nor signing out is the thing this
        // screen wants next, and a filled pair would spend the accent twice.
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            OutlinedButton(
                onClick = viewModel.account::refresh,
                colors = accentOutlinedColors(),
                modifier = Modifier.weight(1f).defaultMinSize(minHeight = Metrics.touch),
            ) {
                Text(stringResource(R.string.account_refresh))
            }
            OutlinedButton(
                onClick = viewModel::signOutAccount,
                colors = accentOutlinedColors(),
                modifier = Modifier.weight(1f).defaultMinSize(minHeight = Metrics.touch),
            ) {
                Text(stringResource(R.string.account_sign_out))
            }
        }
    }

    PlanCard(ready)
    ready.usage.collectionBatches?.let { batches ->
        val context = LocalContext.current
        var noBrowser by remember(ready.user.id) { mutableStateOf(false) }
        SectionCard(title = stringResource(R.string.account_collect, batches)) {
            val files = ready.usage.collectionFiles
            val bytes = ready.usage.collectionBytes
            if (batches > 0 && files != null && bytes != null) {
                Text(stringResource(R.string.account_collect_files, files, formatBytes(bytes)))
                ready.usage.collectionExpiry?.let {
                    val date = java.text.DateFormat.getDateTimeInstance(java.text.DateFormat.MEDIUM, java.text.DateFormat.SHORT)
                    Text(stringResource(R.string.account_collect_expiry, date.format(java.util.Date(it * 1000L))))
                }
            }
            Text(stringResource(R.string.collect_link_info), style = MaterialTheme.typography.bodySmall)
            TertiaryAction(
                label = stringResource(R.string.account_collect_open),
                onClick = {
                    noBrowser = runCatching {
                        val url = viewModel.backendOrigin.trimEnd('/') + "/collect"
                        context.startActivity(Intent(Intent.ACTION_VIEW, url.toUri()))
                    }.isFailure
                },
            )
            if (noBrowser) StatusCard(text = stringResource(R.string.update_no_browser), isError = true)
            key(ready.user.id, viewModel.accountGeneration()) { CollectionForm(viewModel) }
        }
    }
    DevicesCard(viewModel)
    DeleteAccountCard(ready.user.email, viewModel)
}

/**
 * Asking for account deletion (A31 c). Two steps in the app — this button, then
 * a dialog stating what happens — and a third outside it: the server emails a
 * confirmation link to the account's own address, and only opening and
 * confirming that link on relayium.com schedules the deletion.
 *
 * The copy may therefore never say "deleted" or "sent": the request endpoint
 * answers 200 whether or not its throttle let an email go, and nothing is
 * removed until the link is confirmed.
 */
@Composable
private fun DeleteAccountCard(email: String, viewModel: TransferViewModel) {
    val deletion by viewModel.account.deletion.collectAsStateWithLifecycle()
    var confirming by rememberSaveable { mutableStateOf(false) }

    SectionCard(title = stringResource(R.string.account_delete_title)) {
        Text(
            text = stringResource(R.string.account_delete_body, email),
            style = MaterialTheme.typography.bodyMedium,
        )
        when (val d = deletion) {
            is RequestState.Sending -> Busy(R.string.account_delete_requesting)
            is RequestState.Requested ->
                StatusCard(text = stringResource(R.string.account_delete_requested, email), isError = false)
            is RequestState.Failed -> {
                StatusCard(text = stringResource(R.string.account_delete_failed), isError = true)
                Text(
                    text = accountErrorMessage(d.failure),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            is RequestState.Idle -> Unit
        }
        OutlinedButton(
            onClick = { confirming = true },
            enabled = deletion !is RequestState.Sending,
            colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error),
            modifier = Modifier.fillMaxWidth().defaultMinSize(minHeight = Metrics.touch),
        ) {
            Text(stringResource(R.string.account_delete_action))
        }
    }

    if (confirming) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text(stringResource(R.string.account_delete_confirm_title)) },
            text = { Text(stringResource(R.string.account_delete_confirm_body, email)) },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirming = false
                        viewModel.account.requestAccountDeletion()
                    },
                    colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
                    modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
                ) {
                    Text(stringResource(R.string.account_delete_confirm_action))
                }
            },
            dismissButton = {
                TextButton(
                    onClick = { confirming = false },
                    modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
                ) {
                    Text(stringResource(R.string.files_cancel))
                }
            },
        )
    }
}

/** Every number here is the server's. Nothing is recomputed and nothing is
 *  offered for sale: this app makes no billing request of any kind. */
@Composable
private fun PlanCard(ready: AccountState.Ready) {
    SectionCard(
        title = stringResource(R.string.account_plan_title),
        // When the allowance comes back is a standing fact about the figures
        // above it, not a row of its own.
        footnote = stringResource(R.string.account_quota_resets, formatDate(ready.usage.resetsAt)),
    ) {
        Column {
            GroupRow(label = ready.usage.planName.ifBlank { ready.user.planId })
            GroupDivider()
            QuotaRow(
                label = stringResource(R.string.account_quota_traffic),
                used = ready.usage.traffic.used,
                cap = ready.usage.traffic.cap,
                unlimited = ready.usage.traffic.unlimited,
            )
            GroupDivider()
            QuotaRow(
                label = stringResource(R.string.account_quota_storage),
                used = ready.usage.storage.used,
                cap = ready.usage.storage.cap,
                unlimited = ready.usage.storage.unlimited,
            )
        }
    }
}

@Composable
private fun QuotaRow(label: String, used: Long, cap: Long, unlimited: Boolean) {
    Column(modifier = Modifier.padding(bottom = Metrics.tight)) {
        GroupRow(
            label = label,
            value = if (unlimited) {
                // `cap <= 0` is the server's documented spelling of "no limit".
                // A progress bar against no limit would be a bar that can never
                // move, which reads as a broken one.
                stringResource(R.string.account_quota_unlimited, formatBytes(used))
            } else {
                stringResource(R.string.account_quota_used, formatBytes(used), formatBytes(cap))
            },
        )
        if (!unlimited) {
            LinearProgressIndicator(
                progress = { (used.toDouble() / cap).toFloat().coerceIn(0f, 1f) },
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

@Composable
private fun DevicesCard(viewModel: TransferViewModel) {
    val devices by viewModel.account.devices.collectAsStateWithLifecycle()
    var confirming by remember { mutableStateOf<AccountDevice?>(null) }

    LaunchedEffect(Unit) { viewModel.account.loadDevices() }

    SectionCard(title = stringResource(R.string.account_devices_title)) {
        when (val d = devices) {
            is DevicesState.Idle -> Unit
            is DevicesState.Loading -> Busy(R.string.account_devices_loading)
            is DevicesState.Failed -> {
                StatusCard(text = accountErrorMessage(d.failure), isError = true)
                TextButton(
                    onClick = viewModel.account::loadDevices,
                    colors = ButtonDefaults.textButtonColors(
                        contentColor = MaterialTheme.colorScheme.secondary,
                    ),
                    // A floor, never `height`: a fixed height is also a ceiling
                    // and clips this label at font scale 2.
                    modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
                ) {
                    Text(stringResource(R.string.account_retry))
                }
            }
            is DevicesState.Loaded -> {
                if (d.devices.isEmpty()) {
                    Text(
                        text = stringResource(R.string.account_devices_empty),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Column {
                    d.devices.forEachIndexed { index, device ->
                        // Keyed on the SERVER's device id, so a revoke that
                        // shortens the list does not hand one row's remembered
                        // state to whichever device slid into its position.
                        key(device.id) {
                            if (index > 0) GroupDivider()
                            DeviceRow(device) { confirming = device }
                        }
                    }
                }
            }
        }
    }

    confirming?.let { device ->
        AlertDialog(
            onDismissRequest = { confirming = null },
            title = { Text(stringResource(R.string.account_device_revoke_title)) },
            text = {
                Text(
                    stringResource(
                        // Revoking THIS device's own credential ends this
                        // session, and the confirmation says so rather than
                        // letting the user discover it by being signed out.
                        if (device.current) R.string.account_device_revoke_self
                        else R.string.account_device_revoke_body,
                        device.name.ifBlank { stringResource(R.string.account_device_unnamed) },
                    ),
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    confirming = null
                    viewModel.account.revokeDevice(device.id)
                }) {
                    Text(stringResource(R.string.account_device_revoke_confirm))
                }
            },
            dismissButton = {
                TextButton(onClick = { confirming = null }) {
                    Text(stringResource(R.string.files_cancel))
                }
            },
        )
    }
}

@Composable
private fun DeviceRow(device: AccountDevice, onRevoke: () -> Unit) {
    GroupRow(
        label = device.name.ifBlank { stringResource(R.string.account_device_unnamed) },
        secondary = if (device.current) {
            stringResource(R.string.account_device_current)
        } else if (device.lastSeenAt > 0L) {
            stringResource(R.string.account_device_last_seen, formatDate(device.lastSeenAt))
        } else {
            // 0 means the credential has never been used since it was issued —
            // the state most worth revoking, so it is preserved rather than
            // rendered as 1970.
            stringResource(R.string.account_device_never_used)
        },
        trailing = {
            TextButton(
                onClick = onRevoke,
                colors = ButtonDefaults.textButtonColors(
                    contentColor = MaterialTheme.colorScheme.secondary,
                ),
                modifier = Modifier.defaultMinSize(minHeight = Metrics.touch),
            ) {
                Text(stringResource(R.string.account_device_revoke))
            }
        },
    )
}

// ── copy ────────────────────────────────────────────────────────────────────

/**
 * Account failures → the localised sentence to show.
 *
 * Every branch is a CLASSIFICATION, never server prose: these endpoints answer
 * in English, written for a different audience, and some answer with a bare
 * `http.Error` string. [AccountFailure.Kind.SERVER] is the one that carries a
 * diagnostic — the numeric status, which a person can quote — and it is the
 * reason this is a `@Composable` returning a STRING rather than a resource id.
 * Its copy has a `%1$d` in it, so an id resolved without the argument renders
 * the placeholder itself to the user.
 */
@Composable
internal fun accountErrorMessage(failure: AccountFailure): String =
    if (failure.kind == AccountFailure.Kind.SERVER) {
        stringResource(R.string.account_error_server, failure.status)
    } else {
        stringResource(accountErrorText(failure))
    }

/** The unformatted branches. Kept separate so the `when` stays exhaustive over
 *  the enum and a new kind cannot ship without copy. */
private fun accountErrorText(failure: AccountFailure): Int = when (failure.kind) {
    AccountFailure.Kind.NETWORK -> R.string.account_error_network
    AccountFailure.Kind.TIMEOUT -> R.string.account_error_timeout
    AccountFailure.Kind.RESPONSE_TOO_LARGE -> R.string.account_error_too_large
    AccountFailure.Kind.MALFORMED -> R.string.account_error_malformed
    // Handled by accountErrorMessage, which supplies the status argument.
    AccountFailure.Kind.SERVER -> R.string.account_error_server
    AccountFailure.Kind.RATE_LIMITED -> R.string.account_error_rate_limited
    AccountFailure.Kind.INVALID_CREDENTIALS -> R.string.account_error_credentials
    AccountFailure.Kind.NOT_SIGNED_IN -> R.string.account_error_not_signed_in
    AccountFailure.Kind.EMAIL_INVALID -> R.string.account_error_email_invalid
    AccountFailure.Kind.PASSWORD_TOO_SHORT -> R.string.account_error_password_short
    AccountFailure.Kind.EMAIL_TAKEN -> R.string.account_error_email_taken
    AccountFailure.Kind.ACCOUNT_PENDING_DELETION -> R.string.account_error_pending_deletion
    AccountFailure.Kind.DEVICE_DENIED -> R.string.account_error_device_denied
    AccountFailure.Kind.DEVICE_EXPIRED -> R.string.account_error_device_expired
    AccountFailure.Kind.UNTRUSTED_VERIFICATION_URL -> R.string.account_error_untrusted_url
    AccountFailure.Kind.PAIR_TRAFFIC_EXHAUSTED -> R.string.account_error_traffic_spent
    AccountFailure.Kind.PAIR_UNAVAILABLE -> R.string.account_error_pair_unavailable
    AccountFailure.Kind.PAIR_CODE_REJECTED -> R.string.account_error_pair_code
    AccountFailure.Kind.CREDENTIAL_UNUSABLE -> R.string.account_error_credential_unusable
}

/** An epoch second as a date in the user's own locale and time zone. Dates
 *  only: the hour a quota resets or an account is purged is not something this
 *  screen can promise to the minute. */
internal fun formatDate(epochSeconds: Long): String =
    java.text.DateFormat.getDateInstance(java.text.DateFormat.MEDIUM)
        .format(java.util.Date(epochSeconds * 1000L))


@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
private fun CollectionForm(model: TransferViewModel) {
    var reference by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var compare by remember { mutableStateOf(false) }
    var ticket by remember { mutableStateOf<Int?>(null) }
    val watching by model.watchingSubmissions.collectAsStateWithLifecycle()
    val revision by model.arrivalRevision.collectAsStateWithLifecycle()
    val generation = model.accountGeneration()
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { if (generation == model.accountGeneration()) model.watchSubmissions(it) }
    var filter by remember { mutableStateOf(CollectionAccess.Filter.ALL) }
    var page by remember { mutableStateOf<CollectionAccess.Page?>(null) }
    var manual by remember { mutableStateOf(false) }
    val receiptForm = remember { BringIntoViewRequester() }
    var revealReceipt by remember { mutableStateOf(false) }
    var settings by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var cursor by remember { mutableStateOf("") }
    var failed by remember { mutableStateOf(false) }
    var trust by remember { mutableStateOf(false) }
    var stored by remember { mutableStateOf(false) }
    var candidate by remember { mutableStateOf("") }
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    val context = LocalContext.current
    var retryPage by remember { androidx.compose.runtime.mutableIntStateOf(0) }
    var pageFailed by remember { mutableStateOf(false) }
    // One effect owns a page. A delayed update cannot replace another filter, cursor or account.
    LaunchedEffect(cursor, filter, retryPage, if (cursor.isEmpty()) revision else 0) {
        pageFailed = false
        val requested = cursor
        val selected = filter
        val result = try { model.collectionPage(requested, filter = selected) }
        catch (cancelled: kotlinx.coroutines.CancellationException) { throw cancelled }
        catch (_: Exception) { null }
        if (generation == model.accountGeneration() && cursor == requested && selected == filter) {
            if (result != null) page = result
            pageFailed = result == null
        }
    }
    fun showPage(target: String = "", selected: CollectionAccess.Filter = filter) {
        page = null
        query = ""
        reference = ""
        manual = false
        revealReceipt = false
        cursor = target
        filter = selected
        retryPage++
    }
    val download = model.collectionDownload
    val state by download.state.collectAsStateWithLifecycle()
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        ticket?.let { model.collectionFolder(uri, it, compare) }
        ticket = null
    }
    when (val current = state) {
        is CollectionState.Ready -> {
            LaunchedEffect(current) {
                if (trust && candidate.isNotEmpty()) {
                    try { model.collectionTrust(candidate); stored = true }
                    catch (_: Exception) { failed = true }
                }
                candidate = ""
            }
            Text(current.names.joinToString("\n"))
            current.comparison?.let { Text(stringResource(if (it) R.string.collect_match else R.string.collect_mismatch)) }
            if (current.comparisonFailed) Text(stringResource(R.string.collect_compare_failed))
            if (current.canCompare) {
                TextButton(onClick = { compare = true; ticket = download.currentTransfer(); picker.launch(null) },
                    enabled = ticket == null) { Text(stringResource(R.string.collect_compare)) }
            }
            Button(onClick = { compare = false; ticket = download.currentTransfer(); picker.launch(null) }, enabled = ticket == null) {
                Text(stringResource(R.string.collect_save))
            }
        }
        is CollectionState.Loading, is CollectionState.Saving -> CircularProgressIndicator()
        else -> {
            if (current is CollectionState.Failed) Text(stringResource(R.string.collect_failure))
            LaunchedEffect(current) { candidate = "" }
            if (current is CollectionState.Done) {
                LaunchedEffect(current) { if (!current.needsSync) retryPage++ }
                Text(stringResource(R.string.collect_saved))
                if (current.needsSync) {
                    TextButton(onClick = { download.retryCollectionMark() }) { Text(stringResource(R.string.collect_sync_retry)) }
                }
                current.documents.forEachIndexed { index, uri ->
                    TextButton(onClick = {
                        try {
                            context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW)
                                .setDataAndType(uri, context.contentResolver.getType(uri) ?: "*/*")
                                .addFlags(android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION))
                        } catch (_: Exception) { failed = true }
                    }) { Text(stringResource(R.string.collect_open_file, index + 1)) }
                }
            }
            if (failed || pageFailed) Text(stringResource(R.string.collect_failure))
            if (pageFailed) {
                TextButton(onClick = { retryPage++ }) { Text(stringResource(R.string.account_retry)) }
                if (cursor.isNotEmpty()) TextButton(onClick = { showPage() }) { Text(stringResource(R.string.collect_first)) }
            }
            if (page == null && !pageFailed) LinearProgressIndicator(Modifier.fillMaxWidth())
            page?.let { batch ->
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    CollectionAccess.Filter.entries.forEach { selected ->
                        val title = when (selected) {
                            CollectionAccess.Filter.ALL -> stringResource(R.string.collect_all)
                            CollectionAccess.Filter.PENDING -> stringResource(R.string.collect_pending)
                            CollectionAccess.Filter.SOON -> stringResource(R.string.collect_soon)
                        }
                        val count = when (selected) {
                            CollectionAccess.Filter.ALL -> if (filter == selected) batch.total else null
                            CollectionAccess.Filter.PENDING -> batch.pending
                            CollectionAccess.Filter.SOON -> batch.soon
                        }
                        androidx.compose.material3.FilterChip(
                            modifier = Modifier.weight(if (selected == CollectionAccess.Filter.SOON) 1.4f else 1f),
                            selected = selected == filter, onClick = { showPage(selected = selected) },
                            label = { Text(title + (count?.let { " · $it" } ?: "")) },
                        )
                    }
                }
                if (batch.rows.isNotEmpty()) {
                    OutlinedTextField(value = query, onValueChange = { query = it.take(100) },
                        modifier = Modifier.fillMaxWidth(),
                        label = { Text(stringResource(R.string.collect_search)) }, singleLine = true)
                }
                val matches = batch.matches(query)
                if (matches.isEmpty()) {
                    val empty = filter == CollectionAccess.Filter.ALL && query.isBlank() && cursor.isEmpty()
                    Text(stringResource(if (empty) R.string.collect_empty else R.string.collect_no_results))
                    if (!empty) TextButton(onClick = { showPage(selected = CollectionAccess.Filter.ALL) }) {
                        Text(stringResource(R.string.collect_clear))
                    }
                }
                matches.forEach { row ->
                    OutlinedButton(
                        modifier = Modifier.fillMaxWidth(),
                        onClick = { reference = row.reference; manual = true; revealReceipt = true },
                    ) {
                        Column(Modifier.fillMaxWidth()) {
                            Text(row.title, style = MaterialTheme.typography.titleSmall)
                            Text(row.reference + " · " + stringResource(R.string.collect_count, row.files) +
                                if (row.status in listOf("saved", "done")) " ✓" else "")
                            row.expires?.takeIf { it in 1..253402300799L }?.let {
                                Text(stringResource(R.string.collect_until, java.text.DateFormat.getDateTimeInstance(
                                    java.text.DateFormat.SHORT, java.text.DateFormat.SHORT).format(java.util.Date(it * 1000))),
                                    style = MaterialTheme.typography.bodySmall)
                            }
                        }
                    }
                }
                Row {
                    if (cursor.isNotEmpty()) TextButton(onClick = { showPage() }) { Text(stringResource(R.string.collect_first)) }
                    if (batch.next.isNotEmpty()) TextButton(onClick = { showPage(batch.next) }) { Text(stringResource(R.string.collect_next)) }
                    TextButton(onClick = { retryPage++ }) { Text(stringResource(R.string.collect_refresh)) }
                }
            }
            TextButton(onClick = { manual = !manual; revealReceipt = manual }) {
                Text(stringResource(if (manual) R.string.collect_hide else R.string.collect_manual))
            }
            if (manual) {
                LaunchedEffect(Unit) {
                    if (code.isEmpty()) try {
                        model.collectionTrust()?.let { if (code.isEmpty()) code = it; stored = true }
                    } catch (cancelled: kotlinx.coroutines.CancellationException) { throw cancelled }
                    catch (_: Exception) { failed = true }
                }
                LaunchedEffect(revealReceipt) {
                    if (revealReceipt) {
                        androidx.compose.runtime.withFrameNanos { }
                        receiptForm.bringIntoView()
                        revealReceipt = false
                    }
                }
                Column(Modifier.fillMaxWidth().bringIntoViewRequester(receiptForm)) {
                    OutlinedTextField(
                        value = reference, onValueChange = { reference = it.trim().uppercase().take(12) },
                        modifier = Modifier.fillMaxWidth(), singleLine = true, label = { Text(stringResource(R.string.collect_ref)) },
                    )
                    OutlinedTextField(
                        value = code, onValueChange = { code = it.trim() }, singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                        label = { Text(stringResource(R.string.collect_code)) },
                        visualTransformation = PasswordVisualTransformation(),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                    )
                    Row {
                        androidx.compose.material3.Checkbox(checked = trust, onCheckedChange = { trust = it })
                        Text(stringResource(R.string.collect_trust))
                    }
                    if (stored) TextButton(onClick = {
                        scope.launch {
                            try { model.collectionTrust(""); code = ""; stored = false; trust = false }
                            catch (_: Exception) { failed = true }
                        }
                    }) { Text(stringResource(R.string.collect_forget)) }
                    Button(onClick = { failed = false; candidate = code; model.reviewCollection(reference, code); code = "" },
                        enabled = reference.matches(Regex("[0-9A-F]{12}")) && code.length == 43) {
                        Text(stringResource(R.string.collect_review))
                    }
                }
            }
            TextButton(onClick = { settings = !settings }) {
                Text(stringResource(R.string.collect_settings))
            }
            if (settings) {
                Row {
                    androidx.compose.material3.Checkbox(checked = watching, onCheckedChange = { allow ->
                        if (allow && android.os.Build.VERSION.SDK_INT >= 33) permission.launch(android.Manifest.permission.POST_NOTIFICATIONS)
                        else model.watchSubmissions(allow)
                    })
                    Text(stringResource(R.string.collect_watch))
                }
            }
        }
    }
    if (state is CollectionState.Ready || state is CollectionState.Loading || state is CollectionState.Saving) {
        TextButton(onClick = { download.reset() }) { Text(stringResource(android.R.string.cancel)) }
    }
}
