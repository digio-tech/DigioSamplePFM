import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:media_store_plus/media_store_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid) {
    await MediaStore.ensureInitialized();
    MediaStore.appFolder = 'flutter_webview';
  }
  runApp(const MainApp());
}

class MainApp extends StatelessWidget {
  const MainApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'WebView with API',
      theme: ThemeData(
        primarySwatch: Colors.blue,
        useMaterial3: true,
        scaffoldBackgroundColor: Colors.white,
        appBarTheme: AppBarThemeData(backgroundColor: Colors.white),
      ),
      home: const HomeScreen(),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _formKey = GlobalKey<FormState>();
  final TextEditingController _userIdController = TextEditingController();
  final TextEditingController _postIdController = TextEditingController();
  bool _isLoading = false;

  @override
  void dispose() {
    _userIdController.dispose();
    _postIdController.dispose();
    super.dispose();
  }

  void _loadWebView() {
    if (_formKey.currentState!.validate()) {
      final customerId = _userIdController.text.trim();
      final gatewayToken = _postIdController.text.trim();
      final url =
          'https://barbell-stout-dreamless.ngrok-free.dev/fiu_ui/#/pfm/$customerId/qpzpg82ql4m?token_id=$gatewayToken';

      Navigator.push(
        context,
        MaterialPageRoute(builder: (context) => WebViewScreen(initialUrl: url)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Enter Details'), toolbarHeight: 200.0),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TextFormField(
                controller: _userIdController,
                decoration: const InputDecoration(
                  labelText: 'User ID',
                  border: OutlineInputBorder(),
                ),
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'Please enter User ID';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _postIdController,
                decoration: const InputDecoration(
                  labelText: 'Gateway Token',
                  border: OutlineInputBorder(),
                ),
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'Please enter Gateway Token';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                height: 50,
                child: ElevatedButton(
                  onPressed: _isLoading ? null : _loadWebView,
                  child: _isLoading
                      ? const CircularProgressIndicator()
                      : const Text('Load WebView'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class WebViewScreen extends StatefulWidget {
  final String initialUrl;

  const WebViewScreen({super.key, required this.initialUrl});
  @override
  State<WebViewScreen> createState() => _WebViewScreenState();
}

class _WebViewScreenState extends State<WebViewScreen> {
  late WebViewController _controller;
  bool _isLoading = false;
  String _errorMessage = '';

  @override
  void initState() {
    _controller = WebViewController();
    _loadWebView();
    super.initState();
  }

  Future<void> _loadWebView() async {
    final PlatformWebViewControllerCreationParams params;
    if (WebViewPlatform.instance is WebKitWebViewPlatform) {
      params = WebKitWebViewControllerCreationParams(
        // Set to true to allow inspection
      );
    } else {
      params = const PlatformWebViewControllerCreationParams();
    }

    _controller = WebViewController.fromPlatformCreationParams(params)
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (NavigationRequest request) {
            final uri = Uri.parse(request.url);
            print('[NAV] onNavigationRequest scheme=${uri.scheme} host=${uri.host} url=${request.url}');
            if (request.url.startsWith('blob:')) {
              print('[NAV] -> CATEGORY: blob JS bridge, prevented');
              _controller.runJavaScript('''
                fetch("${request.url}")
                  .then(res => res.blob())
                  .then(blob => {
                    const reader = new FileReader();
                    reader.onloadend = () => mfCentralBlobDownload.postMessage(reader.result);
                    reader.readAsDataURL(blob);
                  });
              ''');
              return NavigationDecision.prevent;
            }
            if (request.url.startsWith('data:')) {
              // Android's native DownloadListener (used for QR-code data: URIs)
              // is funneled back into this same onNavigationRequest callback
              // by webview_flutter_android, so this branch covers it on both
              // platforms.
              print('[NAV] -> CATEGORY: data: URI download, prevented');
              _saveDataUrl(request.url);
              return NavigationDecision.prevent;
            }
            if (uri.path.toLowerCase().endsWith('.pdf')) {
              print('[NAV] -> CATEGORY: PDF download, prevented');
              _downloadPdf(uri);
              return NavigationDecision.prevent;
            }
            if (uri.scheme != 'http' && uri.scheme != 'https') {
              print('[NAV] -> CATEGORY 2 candidate: non-http(s) scheme "${uri.scheme}", allowing navigate '
                  '(WebKit/OS may hand this off outside our control)');
            } else {
              print('[NAV] -> allowing navigate (no rule matched); if no matching [PAGE] '
                  'log follows for this exact url, suspect CATEGORY 3 (Universal Link)');
            }
            return NavigationDecision.navigate;
          },
          onPageStarted: (String url) {
            print('[PAGE] onPageStarted url=$url');
            final uri = Uri.parse(url);
            // onPageStarted fires with the final, post-redirect URL on both
            // platforms (unlike onNavigationRequest, which Android's
            // shouldOverrideUrlLoading skips for server-side redirects), so
            // it's the reliable place to catch the standalone completion
            // redirect even after a server-side hop through mfcentral.com.
            if (uri.queryParameters.containsKey('status')) {
              print('[PAGE] -> completion redirect detected');
              _handleFlowCompletion(uri.queryParameters);
              return;
            }
            _injectDownloadAndMessageBridge();
            setState(() {
              _isLoading = true;
              _errorMessage = '';
            });
          },
          onPageFinished: (String url) {
            print('[PAGE] onPageFinished url=$url');
            setState(() {
              _isLoading = false;
            });
          },
          onWebResourceError: (WebResourceError error) {
            print('[PAGE] onWebResourceError url=${error.url} description=${error.description}');
            if (error.description.contains('ERR_CACHE_MISS')) {
              _controller.reload();
              return;
            }
            setState(() {
              _isLoading = false;
              _errorMessage = 'Error loading page: ${error.description}';
            });
          },
        ),
      )
      ..addJavaScriptChannel(
        // Surfaces console-style diagnostics from the injected JS (fetch
        // errors, promise rejections, etc.) that would otherwise fail
        // silently with no visibility on the Dart side.
        'mfCentralDebugLog',
        onMessageReceived: (JavaScriptMessage message) {
          print('[JS] ${message.message}');
        },
      )
      ..addJavaScriptChannel(
        // Fed by two sources: the onNavigationRequest blob: fetch shim
        // (sends a plain data: URL string), and the anchor-click patch in
        // _injectDownloadAndMessageBridge (sends a JSON-wrapped
        // {dataUrl, filename} payload for <a download> blob links).
        'mfCentralBlobDownload',
        onMessageReceived: (JavaScriptMessage message) {
          print('[NAV] mfCentralBlobDownload received ${message.message.length} chars');
          try {
            final decoded = jsonDecode(message.message);
            if (decoded is Map<String, dynamic> && decoded['dataUrl'] != null) {
              _saveDataUrl(
                decoded['dataUrl'] as String,
                filename: decoded['filename'] as String?,
              );
              return;
            }
          } catch (_) {
            // Not JSON — plain data: URL string, handled below.
          }
          _saveDataUrl(message.message);
        },
      )
      ..addJavaScriptChannel(
        // Name is dictated by the CAS flow itself, which auto-detects
        // `window.webkit.messageHandlers.downloadHandler` — do not rename.
        'downloadHandler',
        onMessageReceived: (JavaScriptMessage message) {
          _handleCasDownloadMessage(message.message);
        },
      )
      ..addJavaScriptChannel(
        // Fed by the `window.message` listener injected in
        // _injectDownloadAndMessageBridge below.
        'mfCentralFlowComplete',
        onMessageReceived: (JavaScriptMessage message) {
          try {
            final decoded = jsonDecode(message.message) as Map<String, dynamic>;
            final data = decoded['data'] as Map<String, dynamic>?;
            if (data != null) {
              _handleFlowCompletion(data.map((k, v) => MapEntry(k, v.toString())));
            }
          } catch (_) {
            // Malformed completion payload from the page; ignore.
          }
        },
      )
      ..loadRequest(Uri.parse(widget.initialUrl));
  }

  Future<void> _saveBytes(Uint8List bytes, String filename) async {
    if (Platform.isAndroid) {
      // MediaStore.saveFile requires copying from a temp path — write there
      // first, then let it copy into the real shared /storage/emulated/0/
      // Download (relativePath: FilePath.root), accessible to other apps,
      // with no runtime storage permission needed for the Downloads
      // collection specifically. The plugin deletes the temp file itself.
      final tempDir = await getApplicationDocumentsDirectory();
      final tempFile = File('${tempDir.path}/$filename');
      await tempFile.writeAsBytes(bytes);
      final info = await MediaStore().saveFile(
        tempFilePath: tempFile.path,
        dirType: DirType.download,
        dirName: DirName.download,
        relativePath: FilePath.root,
      );
      print('[SAVE] wrote ${bytes.length} bytes to public Downloads via MediaStore: ${info?.uri}');
      return;
    }
    // iOS has no separate "Downloads" concept — the Documents directory is
    // exposed to the Files app via UIFileSharingEnabled /
    // LSSupportsOpeningDocumentsInPlace in Info.plist instead.
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/$filename');
    await file.writeAsBytes(bytes);
    print('[SAVE] wrote ${await file.length()} bytes to ${file.path}');
  }

  String _filenameForMimeType(String mimeType) {
    final extension = mimeType.contains('/') ? mimeType.split('/').last : 'bin';
    return 'download_${DateTime.now().millisecondsSinceEpoch}.$extension';
  }

  /// Fetches a plain http(s) PDF link (detected by extension, since
  /// webview_flutter doesn't surface a Content-Disposition signal) and
  /// saves it directly — no viewer/share sheet, just stored on device.
  Future<void> _downloadPdf(Uri uri) async {
    try {
      final response = await http.get(uri);
      if (response.statusCode != 200) return;
      final filename = uri.pathSegments.isNotEmpty
          ? uri.pathSegments.last
          : _filenameForMimeType('application/pdf');
      await _saveBytes(response.bodyBytes, filename);
    } catch (_) {
      // Network/file error; nothing more we can do for this heuristic path.
    }
  }

  /// Handles both the blob: JS-bridge payload (used for the MF Central
  /// redirect flow) and Android's data: URI download trigger (used by the
  /// CAS QR-code download) — both arrive as a `data:<mime>;base64,<data>` URL.
  Future<void> _saveDataUrl(String dataUrl, {String? filename}) async {
    final match = RegExp(r'^data:(.*?);base64,(.*)$').firstMatch(dataUrl);
    if (match == null) return;

    final mimeType = match.group(1)!;
    final bytes = base64Decode(match.group(2)!);
    await _saveBytes(bytes, filename ?? _filenameForMimeType(mimeType));
  }

  /// Handles the CAS flow's `{"type": "mfc-cas-download", "data": {"base64":
  /// ..., "filename": ...}}` message, delivered via the `downloadHandler`
  /// channel (iOS auto-detects `window.webkit.messageHandlers.downloadHandler`).
  void _handleCasDownloadMessage(String message) {
    try {
      final decoded = jsonDecode(message) as Map<String, dynamic>;
      if (decoded['type'] != 'mfc-cas-download') return;
      final data = decoded['data'] as Map<String, dynamic>;
      final bytes = base64Decode(data['base64'] as String);
      final filename =
          (data['filename'] as String?) ??
          _filenameForMimeType('application/octet-stream');
      _saveBytes(bytes, filename);
    } catch (_) {
      // Malformed download payload from the page; ignore.
    }
  }

  /// Injects on every page load:
  /// 1. An iOS-only shim that forces `window.webkit.messageHandlers
  ///    .downloadHandler.postMessage` to always send a JSON string, since
  ///    Flutter's WKWebView bridge mangles non-string message bodies.
  /// 2. A `window.message` listener that forwards `mfc-cas-complete` events
  ///    to the `mfCentralFlowComplete` channel, covering iframe/popup delivery.
  /// 3. A patch on `HTMLAnchorElement.prototype.click` that intercepts the
  ///    `<a download href="blob:...">.click()` pattern synchronously — the
  ///    fetch is started in the same call stack as the click, before the
  ///    page's own `revokeObjectURL()` call (often issued right after
  ///    `.click()`) can race an async re-fetch attempt.
  void _injectDownloadAndMessageBridge() {
    _controller.runJavaScript('''
      (function() {
        if (window.webkit && window.webkit.messageHandlers &&
            window.webkit.messageHandlers.downloadHandler) {
          var handler = window.webkit.messageHandlers.downloadHandler;
          var native = handler.postMessage.bind(handler);
          handler.postMessage = function(msg) {
            native(typeof msg === 'string' ? msg : JSON.stringify(msg));
          };
        }
        window.addEventListener('message', function(event) {
          if (event.data && event.data.type === 'mfc-cas-complete') {
            mfCentralFlowComplete.postMessage(JSON.stringify(event.data));
          }
        });
        if (!window.__blobDownloadPatched) {
          window.__blobDownloadPatched = true;
          mfCentralDebugLog.postMessage('anchor click patch installed');
          var originalClick = HTMLAnchorElement.prototype.click;
          HTMLAnchorElement.prototype.click = function() {
            mfCentralDebugLog.postMessage(
              'anchor click override reached: href=' + this.href +
              ' hasDownloadAttr=' + this.hasAttribute('download') +
              ' downloadProp=' + this.download
            );
            if (this.href && this.href.indexOf('blob:') === 0 && this.hasAttribute('download')) {
              var filename = this.getAttribute('download') || 'download';
              mfCentralDebugLog.postMessage('intercepted blob download href=' + this.href + ' filename=' + filename);
              fetch(this.href)
                .then(function(res) { return res.blob(); })
                .then(function(blob) {
                  mfCentralDebugLog.postMessage('blob fetched, size=' + blob.size + ' type=' + blob.type);
                  var reader = new FileReader();
                  reader.onloadend = function() {
                    mfCentralDebugLog.postMessage('blob read complete, posting to Dart');
                    mfCentralBlobDownload.postMessage(
                      JSON.stringify({ dataUrl: reader.result, filename: filename })
                    );
                  };
                  reader.onerror = function() {
                    mfCentralDebugLog.postMessage('FileReader error: ' + reader.error);
                  };
                  reader.readAsDataURL(blob);
                })
                .catch(function(err) {
                  mfCentralDebugLog.postMessage('blob fetch/read FAILED: ' + err);
                });
              return;
            }
            return originalClick.apply(this, arguments);
          };
        }
      })();
    ''');
  }

  /// Handles the "Standalone (direct)" completion delivery — a redirect
  /// carrying `status`/`reqId`/`type` (success) or `status`/`code`/`message`/
  /// `traceId` (error) as query params — as well as the postMessage-forwarded
  /// equivalent from `_injectDownloadAndMessageBridge`.
  void _handleFlowCompletion(Map<String, String> params) {
    final status = params['status'];
    if (status == null || !mounted) return;
    final isSuccess = status == 'success';

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text(isSuccess ? 'Flow Completed' : 'Flow Failed'),
        content: Text(
          isSuccess
              ? 'reqId: ${params['reqId'] ?? '-'}\ntype: ${params['type'] ?? '-'}'
              : 'code: ${params['code'] ?? '-'}\n'
                    'message: ${params['message'] ?? '-'}\n'
                    'traceId: ${params['traceId'] ?? '-'}',
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              Navigator.of(context).pop();
            },
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Digio PFM')),
      body: Column(
        children: [
          Expanded(
            child: _isLoading
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Text(
                        _errorMessage,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.red),
                      ),
                    ),
                  )
                : WebViewWidget(controller: _controller),
          ),
        ],
      ),
    );
  }
}
