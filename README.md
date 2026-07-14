# Flutter_webview_updates

A Flutter WebView sample embedding the MF Central / CAS flow.

# CAS Download & File Storage Integration Guide

This guide covers the new handling required in your Flutter WebView app to
support the CAS flow's QR-code/document download, and how downloaded files
get stored on Android vs iOS. It assumes you're embedding the CAS/MF Central
flow using `webview_flutter`, same as this sample app.

## 1. What's new

The CAS flow delivers downloadable content (e.g. a CAS request QR code) via
a JavaScript message to a handler named `downloadHandler`, instead of a
normal browser download. The CAS flow **auto-detects**
`window.webkit.messageHandlers.downloadHandler` at runtime — the channel
name is fixed and must not be renamed.

Message shape sent by the page:

```json
{
    "type": "mfc-cas-download",
    "data": {
        "base64": "<base64-encoded file bytes>",
        "filename": "cas-request-qr.png"
    }
}
```

Your app needs to:
1. Register a JavaScript channel called `downloadHandler`.
2. Decode the incoming `base64` payload.
3. Save the bytes to a location appropriate for the platform (see below).

## 2. Dependencies

Add these to `pubspec.yaml` if not already present:

```yaml
dependencies:
  path_provider: ^2.1.6
  media_store_plus: ^0.1.3
```

`media_store_plus` is required for Android — without it, files fall back to
app-private storage instead of the public Downloads folder.

## 3. One-time setup

In `main()`, before `runApp`, initialize `MediaStore` on Android:

```dart
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid) {
    await MediaStore.ensureInitialized();
    MediaStore.appFolder = 'your_app_folder_name';
  }
  runApp(const MyApp());
}
```

Skipping this step will cause `MediaStore().saveFile(...)` to throw at
runtime on Android.

## 4. Registering the download channel

Add this alongside your other JavaScript channels when constructing the
`WebViewController`:

```dart
..addJavaScriptChannel(
  // Name is dictated by the CAS flow itself, which auto-detects
  // window.webkit.messageHandlers.downloadHandler — do not rename.
  'downloadHandler',
  onMessageReceived: (JavaScriptMessage message) {
    _handleCasDownloadMessage(message.message);
  },
)
```

## 5. Decoding and saving the file

```dart
void _handleCasDownloadMessage(String message) {
  try {
    final decoded = jsonDecode(message) as Map<String, dynamic>;
    if (decoded['type'] != 'mfc-cas-download') return;
    final data = decoded['data'] as Map<String, dynamic>;
    final bytes = base64Decode(data['base64'] as String);
    final filename = (data['filename'] as String?) ?? 'download.png';
    _saveBytes(bytes, filename);
  } catch (_) {
    // Malformed download payload from the page; ignore.
  }
}
```

## 6. Platform-specific storage

```dart
Future<void> _saveBytes(Uint8List bytes, String filename) async {
  if (Platform.isAndroid) {
    // MediaStore.saveFile requires copying from a temp path — write there
    // first, then let it copy into the public /storage/emulated/0/Download
    // folder (accessible to other apps), with no runtime storage permission
    // needed for the Downloads collection specifically. The plugin deletes
    // the temp file itself.
    final tempDir = await getApplicationDocumentsDirectory();
    final tempFile = File('${tempDir.path}/$filename');
    await tempFile.writeAsBytes(bytes);
    await MediaStore().saveFile(
      tempFilePath: tempFile.path,
      dirType: DirType.download,
      dirName: DirName.download,
      relativePath: FilePath.root,
    );
    return;
  }
  // iOS has no separate "Downloads" concept — the Documents directory is
  // exposed to the Files app via UIFileSharingEnabled /
  // LSSupportsOpeningDocumentsInPlace in Info.plist instead.
  final dir = await getApplicationDocumentsDirectory();
  final file = File('${dir.path}/$filename');
  await file.writeAsBytes(bytes);
}
```

## 7. Platform config

**Android** — `android/app/src/main/AndroidManifest.xml`:

```xml
<uses-permission android:name="android.permission.WRITE_EXTERNAL_STORAGE"
    android:maxSdkVersion="29"/>
```

Add `android:requestLegacyExternalStorage="true"` on the `<application>` tag.

**iOS** — `ios/Runner/Info.plist`:

```xml
<key>UIFileSharingEnabled</key>
<true/>
<key>LSSupportsOpeningDocumentsInPlace</key>
<true/>
```

These expose the app's Documents directory (where saved files land) to the
iOS Files app, since iOS has no shared Downloads folder equivalent.

## 8. iOS message body quirk

Flutter's WKWebView bridge mangles non-string `postMessage` bodies. If the
CAS page ever posts a non-string payload, inject this shim on page load so
`downloadHandler` always receives a JSON string:

```dart
_controller.runJavaScript('''
  if (window.webkit && window.webkit.messageHandlers &&
      window.webkit.messageHandlers.downloadHandler) {
    var handler = window.webkit.messageHandlers.downloadHandler;
    var native = handler.postMessage.bind(handler);
    handler.postMessage = function(msg) {
      native(typeof msg === 'string' ? msg : JSON.stringify(msg));
    };
  }
''');
```

## Checklist

- [ ] Added `path_provider` and `media_store_plus` to `pubspec.yaml`
- [ ] Called `MediaStore.ensureInitialized()` + set `MediaStore.appFolder` in `main()` on Android
- [ ] Registered the `downloadHandler` JavaScript channel (name unchanged)
- [ ] Implemented `_handleCasDownloadMessage` to decode `mfc-cas-download` payloads
- [ ] Implemented platform-specific `_saveBytes` (MediaStore on Android, Documents dir on iOS)
- [ ] Added `WRITE_EXTERNAL_STORAGE` (maxSdkVersion 29) + `requestLegacyExternalStorage` to `AndroidManifest.xml`
- [ ] Added `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace` to `Info.plist`
- [ ] Injected the iOS `postMessage` string-coercion shim on page load
