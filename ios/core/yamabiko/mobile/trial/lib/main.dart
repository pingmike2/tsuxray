// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// The trial: yamabiko's proxy mode running inside an iOS application, to see
// that the Go core runs on a phone and what it costs. It opens no VPN: the
// only traffic that goes through the tunnel is what this screen fetches.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yamabiko_core/yamabiko_core.dart';

import 'report.dart';
import 'strings.dart';

void main() => runApp(const TrialApp());

const exampleConfig = '''
# yamabiko's own configuration, proxy mode.
exits = ["exit=192.0.2.1:15300"]
password = ""
socks-listen = "127.0.0.1:1080"

[streams]
tcp = true
''';

/// From this width on the log stands beside the rest instead of below it: a
/// phone on its side, a tablet.
const wideFrom = 720.0;

class TrialApp extends StatelessWidget {
  const TrialApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'yamabiko trial',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorSchemeSeed: const Color(0xFF2F6F62),
      brightness: Brightness.light,
    ),
    darkTheme: ThemeData(
      colorSchemeSeed: const Color(0xFF2F6F62),
      brightness: Brightness.dark,
    ),
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: const [Locale('en'), Locale('zh')],
    home: const TrialPage(),
  );
}

class TrialPage extends StatefulWidget {
  const TrialPage({super.key});

  @override
  State<TrialPage> createState() => TrialPageState();
}

/// What one fetch through the proxy came to.
class Fetched {
  Fetched(this.status, this.bytes, this.took);
  final int status;
  final int bytes;
  final Duration took;

  double get mbit =>
      took.inMicroseconds == 0 ? 0 : bytes * 8 / took.inMicroseconds;

  @override
  String toString() =>
      'HTTP $status, $bytes bytes in ${took.inMilliseconds} ms (${mbit.toStringAsFixed(2)} Mbit/s)';
}

/// Fetches [url] through the proxy at [proxy] (host:port, HTTP CONNECT).
Future<Fetched> fetchThrough(
  String proxy,
  Uri url, {
  Duration limit = const Duration(seconds: 60),
}) async {
  if (url.scheme == 'http') return _fetchPlain(proxy, url, limit);
  final client = HttpClient()
    ..findProxy = ((_) => 'PROXY $proxy')
    ..connectionTimeout = const Duration(seconds: 15);
  try {
    final started = DateTime.now();
    final request = await client.getUrl(url);
    final response = await request.close().timeout(limit);
    var bytes = 0;
    await for (final chunk in response.timeout(limit)) {
      bytes += chunk.length;
    }
    return Fetched(
      response.statusCode,
      bytes,
      DateTime.now().difference(started),
    );
  } finally {
    client.close(force: true);
  }
}

/// An http: address, over a CONNECT of its own. The proxy takes CONNECT and
/// nothing else, and dart:io asks a proxy for an http: address the plain way,
/// which it answers 501: so the tunnel is asked for here, and the page with a
/// request of HTTP/1.0 through it, whose answer ends where the connection does.
Future<Fetched> _fetchPlain(String proxy, Uri url, Duration limit) async {
  final colon = proxy.lastIndexOf(':');
  final started = DateTime.now();
  final socket = await Socket.connect(
    proxy.substring(0, colon),
    int.parse(proxy.substring(colon + 1)),
    timeout: const Duration(seconds: 15),
  );
  final target = '${url.host}:${url.port}';
  final path =
      (url.path.isEmpty ? '/' : url.path) +
      (url.hasQuery ? '?${url.query}' : '');
  final head = <int>[]; // what has come of the answer's head so far
  var answers = 0, status = 0, bytes = 0;
  final done = Completer<void>();
  socket.listen(
    (chunk) {
      if (answers == 2) {
        bytes += chunk.length;
        return;
      }
      head.addAll(chunk);
      for (
        var end = _headEnd(head);
        end >= 0 && answers < 2;
        end = _headEnd(head)
      ) {
        final line = ascii.decode(head.sublist(0, end), allowInvalid: true);
        final code =
            int.tryParse(line.split(' ').elementAtOrNull(1) ?? '') ?? 0;
        head.removeRange(0, end + 4);
        answers++;
        if (answers == 1 && code == 200) {
          socket.write('GET $path HTTP/1.0\r\nHost: ${url.host}\r\n\r\n');
        } else {
          // The page's answer, or the proxy's refusal of the tunnel.
          status = code;
          bytes = answers == 2 ? head.length : 0;
          if (answers == 1) socket.destroy();
          answers = 2;
        }
      }
    },
    onDone: done.complete,
    onError: done.completeError,
    cancelOnError: true,
  );
  socket.write('CONNECT $target HTTP/1.1\r\nHost: $target\r\n\r\n');
  try {
    await done.future.timeout(limit);
  } finally {
    socket.destroy();
  }
  return Fetched(status, bytes, DateTime.now().difference(started));
}

/// Where the blank line that ends a head begins in [b], or -1.
int _headEnd(List<int> b) {
  for (var i = 0; i + 3 < b.length; i++) {
    if (b[i] == 13 && b[i + 1] == 10 && b[i + 2] == 13 && b[i + 3] == 10) {
      return i;
    }
  }
  return -1;
}

/// What the proxy is doing, as the screen shows it: refused is a start that
/// did not come to anything, ended a proxy that stopped by itself.
enum Phase { stopped, starting, running, refused, ended }

class TrialPageState extends State<TrialPage> with WidgetsBindingObserver {
  final config = TextEditingController(text: exampleConfig);
  final url = TextEditingController(text: 'https://example.com/');
  final logScroll = ScrollController();
  final log = <String>[];
  String version = '';
  String listening = '';
  Phase phase = Phase.stopped;
  String why = ''; // why it did not start, or ended
  bool noCore = false; // the build has no core in it
  bool startedAgain = false; // after the application was in the background
  String result = '';
  bool busy = false;
  bool wasRunning = false; // when the application left the front
  Timer? poll;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restore());
    poll = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(_refresh()),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    poll?.cancel();
    config.dispose();
    url.dispose();
    logScroll.dispose();
    super.dispose();
  }

  // iOS stops an application that is not in front, and may take its sockets
  // while it is stopped: a proxy that was running comes back listening on
  // nothing, with a tunnel the far end has given up on. Coming back to the
  // front, one that was running is started again from the same configuration.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      wasRunning = phase == Phase.running;
    } else if (state == AppLifecycleState.resumed && wasRunning) {
      wasRunning = false;
      unawaited(_restart());
    }
  }

  Future<void> _restore() async {
    final prefs = await SharedPreferences.getInstance();
    final savedConfig = prefs.getString('config');
    final savedUrl = prefs.getString('url');
    final v = await _core(YamabikoCore.version, '');
    if (!mounted) return;
    setState(() {
      if (savedConfig != null) config.text = savedConfig;
      if (savedUrl != null) url.text = savedUrl;
      version = v;
    });
  }

  /// A call into the core that must not take the screen down with it.
  Future<T> _core<T>(Future<T> Function() call, T otherwise) async {
    try {
      return await call();
    } on PlatformException {
      return otherwise;
    } on MissingPluginException {
      return otherwise;
    }
  }

  Future<void> _refresh() async {
    final lines = await _core(YamabikoCore.logs, '');
    final at = await _core(YamabikoCore.listening, '');
    final running = await _core(YamabikoCore.running, false);
    final ended = running ? '' : await _core(YamabikoCore.lastError, '');
    if (!mounted) return;
    final atEnd =
        !logScroll.hasClients ||
        logScroll.position.pixels >= logScroll.position.maxScrollExtent - 24;
    setState(() {
      if (lines.isNotEmpty) {
        log.addAll(lines.split('\n'));
        if (log.length > 400) log.removeRange(0, log.length - 400);
      }
      listening = at;
      if (!busy) {
        if (running) {
          phase = Phase.running;
        } else if (phase == Phase.running) {
          // It was running and no longer is: it ended by itself.
          phase = ended.isEmpty ? Phase.stopped : Phase.ended;
          why = ended;
        }
      }
    });
    if (lines.isNotEmpty && atEnd) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (logScroll.hasClients) {
          logScroll.jumpTo(logScroll.position.maxScrollExtent);
        }
      });
    }
  }

  Future<void> _start({bool again = false}) async {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      busy = true;
      phase = Phase.starting;
      why = '';
      noCore = false;
      startedAgain = false;
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('config', config.text);
    var next = Phase.running;
    var said = '';
    var missing = false;
    var at = '';
    try {
      await YamabikoCore.start(config.text);
      at = await YamabikoCore.listening();
    } on PlatformException catch (e) {
      next = Phase.refused;
      said = e.message ?? e.code;
    } on MissingPluginException {
      next = Phase.refused;
      missing = true;
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      phase = next;
      why = said;
      noCore = missing;
      startedAgain = again && next == Phase.running;
      listening = at;
    });
  }

  Future<void> _stop() async {
    setState(() => busy = true);
    await _core(YamabikoCore.stop, null);
    if (!mounted) return;
    setState(() {
      busy = false;
      phase = Phase.stopped;
      why = '';
      listening = '';
    });
  }

  Future<void> _restart() async {
    if (busy) return;
    setState(() => busy = true);
    await _core(YamabikoCore.stop, null);
    if (!mounted) return;
    await _start(again: true);
  }

  Future<void> _fetch() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final s = Strings.of(context);
    final target = Uri.tryParse(url.text.trim());
    if (target == null || !target.hasScheme || listening.isEmpty) {
      setState(() => result = listening.isEmpty ? s.startFirst : s.notUrl);
      return;
    }
    setState(() => result = s.fetching);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('url', url.text.trim());
    String outcome;
    try {
      outcome = (await fetchThrough(listening, target)).toString();
    } on Exception catch (e) {
      outcome = s.failed('$e');
    }
    if (!mounted) return;
    setState(() => result = outcome);
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.trim().isEmpty || !mounted) return;
    setState(() => config.text = text);
  }

  String _statusText(Strings s) {
    switch (phase) {
      case Phase.starting:
        return s.starting;
      case Phase.running:
        final at = s.listeningOn(listening);
        return startedAgain ? '$at\n${s.restarted}' : at;
      case Phase.refused:
        return noCore ? s.notInBuild : s.didNotStart(why);
      case Phase.ended:
        return s.ended(why);
      case Phase.stopped:
        return s.stopped;
    }
  }

  /// The report for an issue: see report.dart.
  String report() => buildReport(
    core: version,
    device: '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
    status: _statusText(Strings.en).replaceAll('\n', '; '),
    lastFetch: result,
    config: config.text,
    log: log,
  );

  Future<void> _copyReport() async {
    final s = Strings.of(context);
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: report()));
    messenger.showSnackBar(SnackBar(content: Text(s.reportCopied)));
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final mono = theme.textTheme.bodySmall?.copyWith(
      fontFamily: 'Menlo',
      fontFamilyFallback: const ['Courier New', 'monospace'],
    );
    final running = phase == Phase.running;
    final dot = switch (phase) {
      Phase.running => const Color(0xFF2E9E6B),
      Phase.starting => theme.colorScheme.tertiary,
      Phase.refused || Phase.ended => theme.colorScheme.error,
      Phase.stopped => theme.colorScheme.outline,
    };

    final controls = <Widget>[
      // What it is doing.
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 5, right: 10),
            child: Container(
              key: const Key('dot'),
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _statusText(s),
                  key: const Key('status'),
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 2),
                Text(
                  version.isEmpty ? s.coreMissing : version,
                  key: const Key('version'),
                  style: mono,
                ),
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: 16),
      TextField(
        key: const Key('config'),
        controller: config,
        enabled: !running && !busy,
        minLines: 5,
        maxLines: 10,
        autocorrect: false,
        enableSuggestions: false,
        smartDashesType: SmartDashesType.disabled,
        smartQuotesType: SmartQuotesType.disabled,
        keyboardType: TextInputType.multiline,
        style: mono,
        onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
        decoration: InputDecoration(
          labelText: s.configuration,
          alignLabelWithHint: true,
          border: const OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          FilledButton(
            key: const Key('startstop'),
            style: FilledButton.styleFrom(minimumSize: const Size(120, 48)),
            onPressed: busy ? null : (running ? _stop : _start),
            child: Text(running ? s.stop : s.start),
          ),
          TextButton(
            key: const Key('paste'),
            onPressed: running || busy ? null : _paste,
            child: Text(s.paste),
          ),
          TextButton(
            key: const Key('example'),
            onPressed: running || busy
                ? null
                : () => setState(() => config.text = exampleConfig),
            child: Text(s.example),
          ),
        ],
      ),
      const Divider(height: 32),
      TextField(
        key: const Key('url'),
        controller: url,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.go,
        onSubmitted: (_) => _fetch(),
        onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
        decoration: InputDecoration(
          labelText: s.fetchLabel,
          border: const OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          OutlinedButton(
            key: const Key('fetch'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(120, 48)),
            onPressed: _fetch,
            child: Text(s.fetch),
          ),
          Text(result, key: const Key('result')),
        ],
      ),
      const SizedBox(height: 16),
      Text(
        s.note,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    ];

    Widget logPanel({required bool fill}) {
      final text = Scrollbar(
        controller: logScroll,
        child: SingleChildScrollView(
          controller: logScroll,
          padding: const EdgeInsets.all(10),
          child: SizedBox(
            width: double.infinity,
            child: SelectableText(
              log.isEmpty ? s.nothingYet : log.join('\n'),
              key: const Key('log'),
              style: mono,
            ),
          ),
        ),
      );
      final box = DecoratedBox(
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest.withValues(
            alpha: 0.5,
          ),
          borderRadius: BorderRadius.circular(8),
        ),
        child: text,
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(s.log, style: theme.textTheme.titleSmall)),
              TextButton(
                key: const Key('clearlog'),
                onPressed: log.isEmpty ? null : () => setState(log.clear),
                child: Text(s.clear),
              ),
            ],
          ),
          if (fill) Expanded(child: box) else SizedBox(height: 260, child: box),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text('yamabiko · ${s.subtitle}'),
        actions: [
          IconButton(
            key: const Key('report'),
            tooltip: s.copyReport,
            onPressed: _copyReport,
            icon: const Icon(Icons.assignment_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            // Everything on this screen is built at once, so that a field
            // under the keyboard can be brought back into view.
            Widget scroll(List<Widget> children) => SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            );
            if (box.maxWidth >= wideFrom) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 5, child: scroll(controls)),
                  const VerticalDivider(width: 1),
                  Expanded(
                    flex: 4,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: logPanel(fill: true),
                    ),
                  ),
                ],
              );
            }
            return scroll([
              ...controls,
              const Divider(height: 32),
              logPanel(fill: false),
            ]);
          },
        ),
      ),
    );
  }
}
