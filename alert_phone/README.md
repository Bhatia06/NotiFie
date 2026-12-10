# NotiFie

NotiFie is an Android alert app built with Flutter. It registers a phone with
a relay, receives Firebase Cloud Messaging alerts, and plays an alarm that can
be silenced from a full-screen alert. The app also supports sender keys,
private topics, notification permissions, and a local 30-second alarm test.

## Requirements

- Flutter and Dart versions allowed by `pubspec.yaml`
- Android SDK and Java 17
- A Firebase Android app configuration file
- A relay server implementing the `/v1` endpoints used by the app

## Setup

1. Configure Firebase for the Android application and place its
   `google-services.json` at `android/app/google-services.json`. This file is
   intentionally excluded from Git; do not commit service-account credentials
   or signing keys.
2. Set the relay URL in `android/gradle.properties` or pass it to Gradle as
   `-PrelayUrl=https://your-relay`. The default is the local development URL
   `http://127.0.0.1:18080`; non-local relay URLs must use HTTPS.
3. Fetch dependencies and run the app:

   ```sh
   flutter pub get
   flutter run
   ```

4. For a release build, provide an HTTPS relay URL:

   ```sh
   cd android
   ./gradlew app:assembleRelease -PrelayUrl=https://your-relay
   ```

## Validation

```sh
flutter analyze
flutter test
```
