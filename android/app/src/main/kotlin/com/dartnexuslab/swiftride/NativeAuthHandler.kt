package com.dartnexuslab.swiftride

import android.app.Activity
import androidx.credentials.ClearCredentialStateRequest
import androidx.credentials.CredentialManager
import androidx.credentials.CustomCredential
import androidx.credentials.GetCredentialRequest
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.exceptions.NoCredentialException
import com.google.android.libraries.identity.googleid.GetGoogleIdOption
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential
import com.google.android.libraries.identity.googleid.GoogleIdTokenParsingException
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Native Google Sign-In handler using Android Jetpack Credential Manager.
 * Replaces the `google_sign_in` Flutter plugin with the modern system bottom-sheet.
 */
class NativeAuthHandler(private val activity: Activity) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "com.dartnexuslab.swiftride/auth"
        private const val WEB_CLIENT_ID =
            "113634488038-8hsg8je0gp7jbdi2j8ic5cmhnviir3to.apps.googleusercontent.com"
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val credentialManager by lazy { CredentialManager.create(activity) }

    fun attachChannel(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL_NAME).setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "signInWithGoogle" -> handleSignInWithGoogle(result)
            "signOutGoogle" -> handleSignOutGoogle(result)
            else -> result.notImplemented()
        }
    }

    private fun handleSignInWithGoogle(result: MethodChannel.Result) {
        val googleIdOption = GetGoogleIdOption.Builder()
            .setFilterByAuthorizedAccounts(false)
            .setServerClientId(WEB_CLIENT_ID)
            .setAutoSelectEnabled(false)
            .build()

        val request = GetCredentialRequest.Builder()
            .addCredentialOption(googleIdOption)
            .build()

        scope.launch {
            try {
                val response = credentialManager.getCredential(
                    context = activity,
                    request = request
                )
                val credential = response.credential
                if (credential is CustomCredential &&
                    credential.type == GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL
                ) {
                    val googleCred = GoogleIdTokenCredential.createFrom(credential.data)
                    result.success(
                        mapOf(
                            "idToken" to googleCred.idToken,
                            "email" to googleCred.id,
                            "displayName" to (googleCred.displayName ?: ""),
                            "photoUrl" to (googleCred.profilePictureUri?.toString() ?: "")
                        )
                    )
                } else {
                    result.error(
                        "UNEXPECTED_CREDENTIAL",
                        "Received non-Google credential type: ${credential.type}",
                        null
                    )
                }
            } catch (e: GetCredentialCancellationException) {
                result.error("SIGN_IN_CANCELLED", "Google Sign-In was cancelled by user.", null)
            } catch (e: NoCredentialException) {
                result.error("NO_CREDENTIAL", e.message ?: "No Google account available.", null)
            } catch (e: GoogleIdTokenParsingException) {
                result.error("TOKEN_PARSE_ERROR", e.message ?: "Invalid Google ID token.", null)
            } catch (e: GetCredentialException) {
                result.error("SIGN_IN_FAILED", e.message ?: "Credential Manager sign-in failed.", null)
            } catch (e: Exception) {
                result.error("SIGN_IN_ERROR", e.message ?: "Unexpected Google Sign-In error.", null)
            }
        }
    }

    private fun handleSignOutGoogle(result: MethodChannel.Result) {
        scope.launch {
            try {
                credentialManager.clearCredentialState(ClearCredentialStateRequest())
                result.success(true)
            } catch (_: Exception) {
                result.success(false)
            }
        }
    }
}
