# Lumotion: App Privacy answers (App Store Connect, "App Privacy")

These answers describe the app: no analytics of our own, no account, photos/videos/audio processed on the device and never uploaded, a banner ad from Google AdMob (Google Mobile Ads SDK and User Messaging Platform) with the App Tracking Transparency prompt. They match the privacy policy at https://ecomswiftllc.github.io/lumotion/privacy/.

`Sources/Resources/PrivacyInfo.xcprivacy` describes the app's own code only: it collects no data and does no tracking. Apple's documentation says an app's manifest does not need to cover data collected by the third-party SDKs it links to; Google's SDKs ship their own manifests, and Xcode combines them in the privacy report.

## Data collection

"Do you or your third-party partners collect data from this app?" Yes.

| Data type | Collected | Linked to the user | Used to track | Purposes |
|---|---|---|---|---|
| Identifiers: Device ID | Yes | Yes | **Yes** | Third-Party Advertising (and Analytics, as Google reports it) |
| Usage Data: Advertising Data | Yes | Yes | **Yes** | Third-Party Advertising |
| Usage Data: Product Interaction | Yes | Yes | No | Third-Party Advertising |
| Diagnostics: Performance Data | Yes | Yes | No | Third-Party Advertising, Analytics (ad SDK diagnostics) |
| Location: Coarse Location | Yes | **No** | No | Third-Party Advertising |
| Diagnostics: Crash Data | Yes | **No** | No | Analytics |

Everything else: **No**. In particular: Photos or Videos, Audio Data, Contacts, User Content, Name, Email, Purchases, Search History, Browsing History, Precise Location, Health and Fitness, Financial Info, Sensitive Info. The user's photos, videos and audio never leave the device. Camera use is local capture only.

## Tracking

"Does this app use data for tracking?" **Yes**: Device ID and Advertising Data (the IDFA, only if the user allows tracking in the ATT prompt) are used by Google's advertising SDK for third-party advertising. The app shows the ATT prompt after the UMP consent step. `NSUserTrackingUsageDescription` is in Info.plist.

## Notes for the person filling the form

- Answer per Apple's definitions: data a third-party SDK (Google Mobile Ads) collects counts as collected by the app.
- Privacy Policy URL: https://ecomswiftllc.github.io/lumotion/privacy/
- If a later version adds analytics, a crash reporter, sign-in or any upload, update this file, `PrivacyInfo.xcprivacy`, the policy page and the App Store Connect answers together before submitting.
