# Apple login identity and clone signing

The Apple login overlays target the pinned SideStore and SideSign checkouts
after the host-memory patches. When updating a pin to include these changes,
remove the corresponding hunks and rerun the integration checks.

## Login

- The remote sign-in path follows iLoader 2.4.8 (isideload 1.0.2).
  Interactive login uses a v3 record and the updated client metadata for
  GrandSlam and 2FA. A v2 record remains eligible for refresh only while
  active and before a successful v3 login. GrandSlam
  carries the same serial in HTTP headers and client data. A separate Keychain
  record holds the new identifier and ADI. It remains pending until successful
  authentication, so an upgrade alone does not invalidate an existing session.
  An environment mismatch (hsc 433) does not trigger SIM resync or a retry.

- Embedded SideStore uses remote Anisette. Standalone SideStore keeps its
  on-device option. The remote flow uses the same fixed client information
  for registration and login and skips the client_info lookup.
- The v3 and v4 migrations preserve existing Keychain data. A v3 peer must
  request start provisioning data before the client contacts Apple for SPIM.
  A successful registration writes the new ADI immediately and verifies the
  Keychain write before fetching headers. Concurrent fetches share one task.
- Explicit v3 state rejection (-45061) allows one recovery per fetch. Apple
  HTTP errors stop automatic rotation and report the endpoint and status.
  A PTM rejection alone does not establish throttling.
- V3 headers and SIM resync use the same server, identifier and ADI for the
  current session. The session context is omitted from Codable output.
  Numeric v3 routing info takes precedence when available. Missing state,
  an empty challenge or a second 434 fails without falling back to v1.
- GrandSlam and 2FA requests retain the negotiated client information and agent.
  HTTP 429/503 receive at most two retries with the original request. The request
  body, JSON content type and security-code header survive retries. Long or
  unrecognized Retry-After values stop retries, and HTTP 401/403 are not retried.
- SMS challenges use a JSON PUT with a numeric trusted-phone identifier. Existing
  pushed-code / hsc=409 handling is retained. Authentication failures do not
  revoke or rotate signing certificates.

## Certificate recovery and trust

Embedded SideStore must recover its signing P12 from the real LiveContainer
bundle, not the ad-hoc SideStore guest framework. The running host's certificate
is preferred when it is still listed on the portal and its private key can be
loaded. The active cached certificate is the next option. A P12 that decrypts
but has a different serial number is rejected.

Revoking a certificate and reinstalling with a newly issued one changes the
signing identity even when the Apple account stays the same. This fix does not
restore a revoked certificate or bypass system developer trust. Reuse applies
only to still-valid portal certificates with available private keys.

## LiveContainer2 startup

LiveContainerSwiftUI now links SideStoreSupport.framework. Clone export used to
delete this framework together with the embedded SideStore guest, leaving a
required dyld dependency missing. The plain LiveContainer IPA packaging also
removed this dependency. Both IPA variants and clone export now keep it while
still removing the guest app and its metadata. Recreate/reinstall a clone from
the updated primary app to get the corrected payload, retaining its bundle ID.

The clone dependency check inspects the actual archived Mach-O load commands
against the production clone removal policy. It also has a synthetic fixture
that reproduces and rejects the original deletion behavior.

## Verification

```sh
python3 .github/tests/run_apple_login_tests.py /path/to/patched/SideStore
python3 .github/tests/run_host_memory_tests.py /path/to/patched/SideStore
python3 .github/tests/verify_clone_runtime.py --self-test
```

The login tests compile extracted production policies, request builders and
retry code against fake responses. They use no Apple credentials and perform no
network authentication. CI additionally checks the real archived host's clone
dependencies and compiles both apps. Device testing is still needed for Apple
authentication, trust prompts, and the final LiveContainer2 launch.
