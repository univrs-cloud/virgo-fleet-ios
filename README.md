# univrs Fleet for iOS

Opens https://fleet.univrs.cloud in a full-screen web view and adds biometric sign-in (Face ID or Touch ID) through the phone's Secure Enclave, proven to fleet with Apple App Attest.

1. Open Fleet.xcodeproj in Xcode. Signing uses team 96J2Q5Y3U3 and the bundle id cloud.univrs.fleet, with the App Attest and Associated Domains capabilities.
2. Pick the iPhone as the run destination and press Run, or use Product > Archive to send a build to TestFlight.
3. Sign in with your password and code once, then turn on Biometric sign-in in Profile.

Passkeys and push notifications are not available inside the app.
