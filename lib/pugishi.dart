import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as hadesMath;
import 'dart:ui';

import 'package:appsflyer_sdk/appsflyer_sdk.dart'
    show AppsFlyerOptions, AppsflyerSdk;
import 'package:device_info_plus/device_info_plus.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show MethodCall, MethodChannel, SystemUiOverlayStyle, SystemChrome;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as hadesTimezoneData;
import 'package:timezone/timezone.dart' as hadesTimezone;
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

// Если эти классы есть в main.dart – оставь импорт.
import 'main.dart' show MafiaHarbor, CaptainHarbor, BillHarbor;

// ============================================================================
// Hades инфраструктура (бывшая Dress Retro инфраструктура)
// ============================================================================

class HadesLogger {
  const HadesLogger();

  void hadesLogInfo(Object hadesMessage) =>
      debugPrint('[DressRetroLogger] $hadesMessage');

  void hadesLogWarn(Object hadesMessage) =>
      debugPrint('[DressRetroLogger/WARN] $hadesMessage');

  void hadesLogError(Object hadesMessage) =>
      debugPrint('[DressRetroLogger/ERR] $hadesMessage');
}

class HadesVault {
  static final HadesVault sharedInstance = HadesVault._internalConstructor();
  HadesVault._internalConstructor();
  factory HadesVault() => sharedInstance;

  final HadesLogger hadesLoggerInstance = const HadesLogger();
}

// ============================================================================
// Константы (статистика/кеш) — строки в кавычках не меняем
// ============================================================================

const String MetrLoadedOnceKey = 'wheel_loaded_once';
const String MetrStatEndpoint = 'https://getgame.portalroullete.bar/stat';
const String MetrCachedFcmKey = 'wheel_cached_fcm';

// НОВОЕ: ключи для сохранения SafeArea и цвета в SharedPreferences
const String HadesSafeAreaEnabledKey = 'safearea_enabled';
const String HadesSafeAreaColorKey = 'safearea_color';

// ---------------- Bank constants (из первого main.dart) ----------------

const Set<String> kBankSchemes = {
  'td',
  'rbc',
  'cibc',
  'scotiabank',
  'bmo',
  'bmodigitalbanking',
  'desjardins',
  'tangerine',
  'nationalbank',
  'simplii',
  'dominotoronto',
};

const Set<String> kBankDomains = {
  'td.com',
  'tdcanadatrust.com',
  'easyweb.td.com',
  'rbc.com',
  'royalbank.com',
  'online.royalbank.com',
  'cibc.com',
  'cibc.ca',
  'online.cibc.com',
  'scotiabank.com',
  'scotiaonline.scotiabank.com',
  'bmo.com',
  'bmo.ca',
  'bmodigitalbanking.com',
  'desjardins.com',
  'tangerine.ca',
  'nbc.ca',
  'nationalbank.ca',
  'simplii.com',
  'simplii.ca',
  'dominotoronto.com',
  'dominobank.com',
};

// ============================================================================
// Утилиты: HadesKit (бывший DressRetroKit)
// ============================================================================

class HadesKit {
  static bool hadesLooksLikeBareMail(Uri hadesUri) {
    final String hadesScheme = hadesUri.scheme;
    if (hadesScheme.isNotEmpty) return false;
    final String hadesRaw = hadesUri.toString();
    return hadesRaw.contains('@') && !hadesRaw.contains(' ');
  }

  static Uri hadesToMailto(Uri hadesUri) {
    final String hadesFull = hadesUri.toString();
    final List<String> hadesBits = hadesFull.split('?');
    final String hadesWho = hadesBits.first;
    final Map<String, String> hadesQuery =
    hadesBits.length > 1 ? Uri.splitQueryString(hadesBits[1]) : <String, String>{};
    return Uri(
      scheme: 'mailto',
      path: hadesWho,
      queryParameters: hadesQuery.isEmpty ? null : hadesQuery,
    );
  }

  static Uri hadesGmailize(Uri hadesMailUri) {
    final Map<String, String> hadesQp = hadesMailUri.queryParameters;
    final Map<String, String> hadesParams = <String, String>{
      'view': 'cm',
      'fs': '1',
      if (hadesMailUri.path.isNotEmpty) 'to': hadesMailUri.path,
      if ((hadesQp['subject'] ?? '').isNotEmpty) 'su': hadesQp['subject']!,
      if ((hadesQp['body'] ?? '').isNotEmpty) 'body': hadesQp['body']!,
      if ((hadesQp['cc'] ?? '').isNotEmpty) 'cc': hadesQp['cc']!,
      if ((hadesQp['bcc'] ?? '').isNotEmpty) 'bcc': hadesQp['bcc']!,
    };
    return Uri.https('mail.google.com', '/mail/', hadesParams);
  }

  static String hadesDigitsOnly(String hadesSource) =>
      hadesSource.replaceAll(RegExp(r'[^0-9+]'), '');
}

// ============================================================================
// Сервис открытия ссылок: HadesLinker (бывший DressRetroLinker)
// ============================================================================

class HadesLinker {
  static Future<bool> hadesOpen(Uri hadesUri) async {
    try {
      if (await launchUrl(
        hadesUri,
        mode: LaunchMode.inAppBrowserView,
      )) {
        return true;
      }
      return await launchUrl(
        hadesUri,
        mode: LaunchMode.externalApplication,
      );
    } catch (hadesError) {
      debugPrint('DressRetroLinker error: $hadesError; url=$hadesUri');
      try {
        return await launchUrl(
          hadesUri,
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {
        return false;
      }
    }
  }
}

// ============================================================================
// Bank helpers (из первого main.dart)
// ============================================================================

bool hadesIsBankScheme(Uri uri) {
  final String scheme = uri.scheme.toLowerCase();
  return kBankSchemes.contains(scheme);
}

bool hadesIsBankDomain(Uri uri) {
  final String host = uri.host.toLowerCase();
  if (host.isEmpty) return false;

  for (final String bank in kBankDomains) {
    final String bankHost = bank.toLowerCase();
    if (host == bankHost || host.endsWith('.$bankHost')) {
      return true;
    }
  }
  return false;
}

Future<bool> hadesOpenBank(Uri uri) async {
  try {
    if (hadesIsBankScheme(uri)) {
      final bool ok = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      return ok;
    }

    if ((uri.scheme == 'http' || uri.scheme == 'https') &&
        hadesIsBankDomain(uri)) {
      final bool ok = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      return ok;
    }
  } catch (e) {
    debugPrint('NcupOpenBank error: $e; url=$uri');
  }
  return false;
}

// ============================================================================
// FCM Background Handler
// ============================================================================

@pragma('vm:entry-point')
Future<void> hadesFcmBackgroundHandler(RemoteMessage hadesMessage) async {
  debugPrint("Spin ID: ${hadesMessage.messageId}");
  debugPrint("Spin Data: ${hadesMessage.data}");
}

// ============================================================================
// HadesDeviceProfile (бывший DressRetroDeviceProfile)
// ============================================================================

class HadesDeviceProfile {
  String? hadesDeviceId;
  String? hadesSessionId = 'wheel-one-off';
  String? hadesPlatformKind;
  String? hadesOsBuild;
  String? hadesAppVersion;
  String? hadesLocaleCode;
  String? hadesTimezoneName;
  bool hadesPushEnabled = true;

  // Новый UA из WebView
  String? hadesBaseUserAgent;

  // Для SafeArea
  bool hadesSafeAreaEnabled = false;
  String? hadesSafeAreaColor;

  Future<void> hadesInitialize() async {
    try {
      hadesTimezoneData.initializeTimeZones();
    } catch (_) {}

    final DeviceInfoPlugin hadesInfoPlugin = DeviceInfoPlugin();

    if (Platform.isAndroid) {
      final AndroidDeviceInfo hadesAndroidInfo =
      await hadesInfoPlugin.androidInfo;
      hadesDeviceId = hadesAndroidInfo.id;
      hadesPlatformKind = 'android';
      hadesOsBuild = hadesAndroidInfo.version.release;
    } else if (Platform.isIOS) {
      final IosDeviceInfo hadesIosInfo = await hadesInfoPlugin.iosInfo;
      hadesDeviceId = hadesIosInfo.identifierForVendor;
      hadesPlatformKind = 'ios';
      hadesOsBuild = hadesIosInfo.systemVersion;
    }

    final PackageInfo hadesPackageInfo = await PackageInfo.fromPlatform();
    hadesAppVersion = hadesPackageInfo.version;
    hadesLocaleCode = Platform.localeName.split('_').first;
    hadesTimezoneName = hadesTimezone.local.name;
    hadesSessionId = 'wheel-${DateTime.now().millisecondsSinceEpoch}';
  }

  Map<String, dynamic> hadesAsMap({String? hadesFcmToken}) =>
      <String, dynamic>{
        'fcm_token': hadesFcmToken ?? 'missing_token',
        'device_id': hadesDeviceId ?? 'missing_id',
        'app_name': 'hadshabbit',
        'instance_id': hadesSessionId ?? 'missing_session',
        'platform': hadesPlatformKind ?? 'missing_system',
        'os_version': hadesOsBuild ?? 'missing_build',
        'app_version': hadesAppVersion ?? 'missing_app',
        'language': hadesLocaleCode ?? 'en',
        'timezone': hadesTimezoneName ?? 'UTC',
        'push_enabled': hadesPushEnabled,
        'fthcashier': 'true',
        'safearea': hadesSafeAreaEnabled,
        'safearea_color': hadesSafeAreaColor ?? '',
        'base_ua': hadesBaseUserAgent ?? '',
      };
}

// ============================================================================
// AppsFlyer шпион: HadesSpy (бывший DressRetroSpy)
// ============================================================================

class HadesSpy {
  AppsFlyerOptions? hadesOptions;
  AppsflyerSdk? hadesSdk;

  String hadesAppsFlyerUid = '';
  String hadesAppsFlyerData = '';

  void hadesStart({VoidCallback? hadesOnUpdate}) {
    final AppsFlyerOptions hadesOpts = AppsFlyerOptions(
      afDevKey: 'qsBLmy7dAXDQhowM8V3ca4',
      appId: '6786319576',
      showDebug: true,
      timeToWaitForATTUserAuthorization: 0,
    );

    hadesOptions = hadesOpts;
    hadesSdk = AppsflyerSdk(hadesOpts);

    hadesSdk?.initSdk(
      registerConversionDataCallback: true,
      registerOnAppOpenAttributionCallback: true,
      registerOnDeepLinkingCallback: true,
    );

    hadesSdk?.startSDK(
      onSuccess: () =>
          HadesVault().hadesLoggerInstance.hadesLogInfo('WheelSpy started'),
      onError: (hadesCode, hadesMsg) => HadesVault()
          .hadesLoggerInstance
          .hadesLogError('WheelSpy error $hadesCode: $hadesMsg'),
    );

    hadesSdk?.onInstallConversionData((hadesValue) {
      hadesAppsFlyerData = hadesValue.toString();
      hadesOnUpdate?.call();
    });

    hadesSdk?.getAppsFlyerUID().then((hadesValue) {
      hadesAppsFlyerUid = hadesValue.toString();
      hadesOnUpdate?.call();
    });
  }
}

// ============================================================================
// Мост для FCM токена: HadesFcmBridge (бывший DressRetroFcmBridge)
// ============================================================================

class HadesFcmBridge {
  final HadesLogger hadesLog = const HadesLogger();
  String? hadesToken;
  final List<void Function(String)> hadesWaiters = <void Function(String)>[];

  String? get hadesCurrentToken => hadesToken;

  HadesFcmBridge() {
    const MethodChannel('com.example.fcm/token')
        .setMethodCallHandler((MethodCall hadesCall) async {
      if (hadesCall.method == 'setToken') {
        final String hadesTokenString = hadesCall.arguments as String;
        if (hadesTokenString.isNotEmpty) {
          hadesSetToken(hadesTokenString);
        }
      }
    });

    hadesRestoreToken();
  }

  Future<void> hadesRestoreToken() async {
    try {
      final SharedPreferences hadesPrefs = await SharedPreferences.getInstance();
      final String? hadesCached = hadesPrefs.getString(MetrCachedFcmKey);
      if (hadesCached != null && hadesCached.isNotEmpty) {
        hadesSetToken(hadesCached, hadesNotify: false);
      }
    } catch (_) {}
  }

  Future<void> hadesPersistToken(String hadesNewToken) async {
    try {
      final SharedPreferences hadesPrefs = await SharedPreferences.getInstance();
      await hadesPrefs.setString(MetrCachedFcmKey, hadesNewToken);
    } catch (_) {}
  }

  void hadesSetToken(
      String hadesNewToken, {
        bool hadesNotify = true,
      }) {
    hadesToken = hadesNewToken;
    hadesPersistToken(hadesNewToken);
    if (hadesNotify) {
      for (final void Function(String) hadesCallback
      in List<void Function(String)>.from(hadesWaiters)) {
        try {
          hadesCallback(hadesNewToken);
        } catch (hadesErr) {
          hadesLog.hadesLogWarn('fcm waiter error: $hadesErr');
        }
      }
      hadesWaiters.clear();
    }
  }

  Future<void> hadesWaitForToken(
      Function(String hadesTokenValue) hadesOnToken,
      ) async {
    try {
      await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      if ((hadesToken ?? '').isNotEmpty) {
        hadesOnToken(hadesToken!);
        return;
      }

      hadesWaiters.add(hadesOnToken);
    } catch (hadesErr) {
      hadesLog.hadesLogError('wheelWaitToken error: $hadesErr');
    }
  }
}

// ============================================================================
// HadesLoader (новый лоадер)
// ============================================================================

class HadesLoader extends StatefulWidget {
  const HadesLoader({Key? key}) : super(key: key);

  @override
  State<HadesLoader> createState() => _HadesLoaderState();
}

class _HadesLoaderState extends State<HadesLoader>
    with SingleTickerProviderStateMixin {
  late AnimationController hadesController;

  static const Color hadesBackgroundColor = Color(0xFF05071B);

  @override
  void initState() {
    super.initState();
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.black,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
    ));
    hadesController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat();
  }

  @override
  void dispose() {
    hadesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: hadesBackgroundColor,
      child: AnimatedBuilder(
        animation: hadesController,
        builder: (BuildContext context, Widget? child) {
          final double hadesPhase = hadesController.value * 2 * hadesMath.pi;
          return CustomPaint(
            painter: HadesLoaderPainter(
              hadesPhase: hadesPhase,
            ),
            child: const SizedBox.expand(),
          );
        },
      ),
    );
  }
}

class HadesLoaderPainter extends CustomPainter {
  final double hadesPhase;

  HadesLoaderPainter({
    required this.hadesPhase,
  });

  @override
  void paint(Canvas hadesCanvas, Size hadesSize) {
    final double hadesWidth = hadesSize.width;
    final double hadesHeight = hadesSize.height;

    final Paint hadesBackgroundPaint = Paint()
      ..color = const Color(0xFF05071B)
      ..style = PaintingStyle.fill;
    hadesCanvas.drawRect(Offset.zero & hadesSize, hadesBackgroundPaint);

    final double hadesPulse = (hadesMath.sin(hadesPhase) + 1) / 2;

    final Paint hadesCirclePaint = Paint()
      ..style = PaintingStyle.fill
      ..shader = RadialGradient(
        colors: <Color>[
          Colors.red.withOpacity(0.14 + 0.16 * hadesPulse),
          Colors.transparent,
        ],
      ).createShader(
        Rect.fromCircle(
          center: Offset(hadesWidth * 0.5, hadesHeight * 0.45),
          radius: hadesHeight * (0.4 + 0.15 * hadesPulse),
        ),
      );

    hadesCanvas.drawCircle(
      Offset(hadesWidth * 0.5, hadesHeight * 0.45),
      hadesHeight * (0.4 + 0.15 * hadesPulse),
      hadesCirclePaint,
    );

    final Paint hadesOuterPaint = Paint()
      ..style = PaintingStyle.fill
      ..shader = RadialGradient(
        colors: <Color>[
          Colors.redAccent.withOpacity(0.10 + 0.10 * (1 - hadesPulse)),
          Colors.transparent,
        ],
      ).createShader(
        Rect.fromCircle(
          center: Offset(hadesWidth * 0.5, hadesHeight * 0.45),
          radius: hadesHeight * (0.55 + 0.10 * (1 - hadesPulse)),
        ),
      );
    hadesCanvas.drawCircle(
      Offset(hadesWidth * 0.5, hadesHeight * 0.45),
      hadesHeight * (0.55 + 0.10 * (1 - hadesPulse)),
      hadesOuterPaint,
    );

    final double hadesBaseSize = hadesWidth * 0.35;
    final double hadesFontSize =
        hadesBaseSize + hadesPulse * (hadesBaseSize * 0.15);

    const String hadesLetter = 'N';
    const String hadesWord = 'CUP';

    final TextPainter hadesLetterPainter = TextPainter(
      text: TextSpan(
        text: hadesLetter,
        style: TextStyle(
          fontSize: hadesFontSize,
          fontWeight: FontWeight.w900,
          color: Colors.red.shade600,
          letterSpacing: 4,
          shadows: <Shadow>[
            Shadow(
              color: Colors.redAccent.withOpacity(0.8),
              blurRadius: 22 + 18 * hadesPulse,
              offset: const Offset(0, 0),
            ),
            Shadow(
              color: Colors.black.withOpacity(0.8),
              blurRadius: 8,
              offset: const Offset(0, 4),
            ),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: hadesWidth);

    final double hadesLetterX = (hadesWidth - hadesLetterPainter.width) / 2;
    final double hadesLetterY = (hadesHeight - hadesLetterPainter.height) / 2;

    final Offset hadesLetterOffset = Offset(hadesLetterX, hadesLetterY);

    final Rect hadesLetterRect = Rect.fromCenter(
      center: Offset(hadesWidth / 2, hadesHeight / 2),
      width: hadesLetterPainter.width * 1.4,
      height: hadesLetterPainter.height * 1.6,
    );

    final Paint hadesGlowPaint = Paint()
      ..maskFilter = MaskFilter.blur(
        BlurStyle.normal,
        28 + 24 * hadesPulse,
      )
      ..color = Colors.red.withOpacity(0.7 + 0.2 * hadesPulse);

    hadesCanvas.saveLayer(hadesLetterRect, hadesGlowPaint);
    hadesLetterPainter.paint(hadesCanvas, hadesLetterOffset);
    hadesCanvas.restore();

    hadesLetterPainter.paint(hadesCanvas, hadesLetterOffset);

    final double hadesCupFontSize = hadesWidth * 0.11;

    final TextPainter hadesCupPainterReal = TextPainter(
      text: TextSpan(
        text: hadesWord,
        style: TextStyle(
          fontSize: hadesCupFontSize,
          fontWeight: FontWeight.w600,
          color: Colors.red.shade100.withOpacity(0.95),
          letterSpacing: 5,
          shadows: <Shadow>[
            Shadow(
              color: Colors.redAccent.withOpacity(0.7),
              blurRadius: 12 + 10 * hadesPulse,
              offset: const Offset(0, 0),
            ),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: hadesWidth);

    final double hadesCupX = (hadesWidth - hadesCupPainterReal.width) / 2;
    final double hadesCupY =
        hadesLetterY + hadesLetterPainter.height + hadesHeight * 0.03;

    final Offset hadesCupOffset = Offset(hadesCupX, hadesCupY);
    hadesCupPainterReal.paint(hadesCanvas, hadesCupOffset);
  }

  @override
  bool shouldRepaint(covariant HadesLoaderPainter hadesOldDelegate) =>
      hadesOldDelegate.hadesPhase != hadesPhase;
}

// ============================================================================
// Статистика (HadesFinalUrl / HadesPostStat) — строки не меняем
// ============================================================================

Future<String> hadesFinalUrl(
    String hadesStartUrl, {
      int hadesMaxHops = 10,
    }) async {
  final HttpClient hadesClient = HttpClient();

  try {
    Uri hadesCurrentUri = Uri.parse(hadesStartUrl);

    for (int hadesI = 0; hadesI < hadesMaxHops; hadesI++) {
      final HttpClientRequest hadesRequest =
      await hadesClient.getUrl(hadesCurrentUri);
      hadesRequest.followRedirects = false;
      final HttpClientResponse hadesResponse = await hadesRequest.close();

      if (hadesResponse.isRedirect) {
        final String? hadesLoc =
        hadesResponse.headers.value(HttpHeaders.locationHeader);
        if (hadesLoc == null || hadesLoc.isEmpty) break;

        final Uri hadesNextUri = Uri.parse(hadesLoc);
        hadesCurrentUri = hadesNextUri.hasScheme
            ? hadesNextUri
            : hadesCurrentUri.resolveUri(hadesNextUri);
        continue;
      }

      return hadesCurrentUri.toString();
    }

    return hadesCurrentUri.toString();
  } catch (hadesError) {
    debugPrint('wheelFinalUrl error: $hadesError');
    return hadesStartUrl;
  } finally {
    hadesClient.close(force: true);
  }
}

Future<void> hadesPostStat({
  required String hadesEvent,
  required int hadesTimeStart,
  required String hadesUrl,
  required int hadesTimeFinish,
  required String hadesAppSid,
  int? hadesFirstPageTs,
}) async {
  try {
    final String hadesResolvedUrl = await hadesFinalUrl(hadesUrl);
    final Map<String, dynamic> hadesPayload = <String, dynamic>{
      'event': hadesEvent,
      'timestart': hadesTimeStart,
      'timefinsh': hadesTimeFinish,
      'url': hadesResolvedUrl,
      'appleID': '6755681349',
      'open_count': '$hadesAppSid/$hadesTimeStart',
    };

    debugPrint('wheelStat $hadesPayload');

    final http.Response hadesResp = await http.post(
      Uri.parse('$MetrStatEndpoint/$hadesAppSid'),
      headers: <String, String>{
        'Content-Type': 'application/json',
      },
      body: jsonEncode(hadesPayload),
    );

    debugPrint('wheelStat resp=${hadesResp.statusCode} body=${hadesResp.body}');
  } catch (hadesError) {
    debugPrint('wheelPostStat error: $hadesError');
  }
}

// ============================================================================
// WebView-экран: HadesTableView (бывший DressRetroTableView)
// SafeArea + SafeArea color + localStorage подхватываются из SharedPreferences
// ============================================================================

class HadesTableView extends StatefulWidget with WidgetsBindingObserver {
  String hadesStartingUrl;
  HadesTableView(this.hadesStartingUrl, {super.key});

  @override
  State<HadesTableView> createState() => _HadesTableViewState(hadesStartingUrl);
}

class _HadesTableViewState extends State<HadesTableView>
    with WidgetsBindingObserver {
  _HadesTableViewState(this.hadesCurrentUrl);

  final HadesVault hadesVaultInstance = HadesVault();

  late InAppWebViewController hadesWebViewController;
  String? hadesPushToken;
  final HadesDeviceProfile hadesDeviceProfileInstance = HadesDeviceProfile();
  final HadesSpy hadesSpyInstance = HadesSpy();

  bool hadesOverlayBusy = false;
  String hadesCurrentUrl;
  DateTime? hadesLastPausedAt;

  bool hadesLoadedOnceSent = false;
  int? hadesFirstPageTimestamp;
  int hadesStartLoadTimestamp = 0;

  // --------- Социальные / внешние хосты / схемы ---------

  final Set<String> hadesExternalHosts = <String>{
    't.me',
    'telegram.me',
    'telegram.dog',
    'wa.me',
    'api.whatsapp.com',
    'chat.whatsapp.com',
    'bnl.com',
    'www.bnl.com',
    'facebook.com',
    'www.facebook.com',
    'm.facebook.com',
    'instagram.com',
    'www.instagram.com',
    'twitter.com',
    'www.twitter.com',
    'x.com',
    'www.x.com',
  };

  final Set<String> hadesExternalSchemes = <String>{
    'tg',
    'telegram',
    'whatsapp',
    'bnl',
    'fb-messenger',
    'sgnl',
    'tel',
    'mailto',
  };

  final Set<String> hadesSpecialSchemes = <String>{
    'tg',
    'telegram',
    'whatsapp',
    'viber',
    'skype',
    'fb-messenger',
    'sgnl',
    'tel',
    'mailto',
    'bnl',
  };

  // --------- UserAgent + SafeArea ---------

  String? _hadesBaseUserAgent;
  String _hadesCurrentUserAgent = '';
  String? _hadesServerUserAgent;
  bool _hadesIsInGoogleAuth = false;

  bool _hadesSafeAreaEnabled = false;
  Color _hadesSafeAreaBackgroundColor = Colors.black;

  // --------- POPUP (window.open) ---------

  InAppWebViewController? _hadesPopupWebViewController;
  bool _hadesIsPopupVisible = false;
  String? _hadesPopupUrl;
  CreateWindowAction? _hadesPopupCreateAction;
  bool _hadesPopupCanGoBack = false;
  String? _hadesPopupCurrentUrl;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);
    FirebaseMessaging.onBackgroundMessage(hadesFcmBackgroundHandler);

    hadesFirstPageTimestamp = DateTime.now().millisecondsSinceEpoch;

    // 1) SafeArea state (enabled + color) подхватываем из SharedPreferences
    _hadesLoadSafeAreaFromPrefs();

    // 2) Push
    hadesInitPushAndGetToken();

    // 3) Профиль устройства -> localStorage + SharedPreferences (app_data)
    hadesDeviceProfileInstance.hadesInitialize().then((_) async {
      if (!mounted) return;
      await _hadesUpdateLocalStorage();
    });

    // 4) FCM + AppsFlyer
    hadesWireForegroundPushHandlers();
    hadesBindPlatformNotificationTap();
    hadesSpyInstance.hadesStart(hadesOnUpdate: () {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState hadesState) {
    if (hadesState == AppLifecycleState.paused) {
      hadesLastPausedAt = DateTime.now();
    }
    if (hadesState == AppLifecycleState.resumed) {
      if (Platform.isIOS && hadesLastPausedAt != null) {
        final DateTime hadesNow = DateTime.now();
        final Duration hadesDrift = hadesNow.difference(hadesLastPausedAt!);
        if (hadesDrift > const Duration(minutes: 25)) {
          hadesForceReloadToLobby();
        }
      }
      hadesLastPausedAt = null;
    }
  }

  void hadesForceReloadToLobby() {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((Duration hadesDuration) {
      if (!mounted) return;
      // здесь можно вернуть в MafiaHarbor/CaptainHarbor/BillHarbor при необходимости
    });
  }

  // --------------------------------------------------------------------------
  // Push / FCM
  // --------------------------------------------------------------------------

  void hadesWireForegroundPushHandlers() {
    FirebaseMessaging.onMessage.listen((RemoteMessage hadesMsg) {
      if (hadesMsg.data['uri'] != null) {
        hadesNavigateTo(hadesMsg.data['uri'].toString());
      } else {
        hadesReturnToCurrentUrl();
      }
    });

    FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage hadesMsg) {
      if (hadesMsg.data['uri'] != null) {
        hadesNavigateTo(hadesMsg.data['uri'].toString());
      } else {
        hadesReturnToCurrentUrl();
      }
    });
  }

  void hadesNavigateTo(String hadesNewUrl) async {
    await hadesWebViewController.loadUrl(
      urlRequest: URLRequest(url: WebUri(hadesNewUrl)),
    );
  }

  void hadesReturnToCurrentUrl() async {
    Future<void>.delayed(const Duration(seconds: 3), () {
      hadesWebViewController.loadUrl(
        urlRequest: URLRequest(url: WebUri(hadesCurrentUrl)),
      );
    });
  }

  Future<void> hadesInitPushAndGetToken() async {
    final FirebaseMessaging hadesFm = FirebaseMessaging.instance;
    await hadesFm.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );
    hadesPushToken = await hadesFm.getToken();
  }

  // --------------------------------------------------------------------------
  // Привязка канала: тап по уведомлению из native
  // --------------------------------------------------------------------------

  void hadesBindPlatformNotificationTap() {
    MethodChannel('com.example.fcm/notification')
        .setMethodCallHandler((MethodCall hadesCall) async {
      if (hadesCall.method == "onNotificationTap") {
        final Map<String, dynamic> hadesPayload =
        Map<String, dynamic>.from(hadesCall.arguments);
        debugPrint("URI from platform tap: ${hadesPayload['uri']}");
        final String? hadesUriString = hadesPayload["uri"]?.toString();
        if (hadesUriString != null && !hadesUriString.contains("Нет URI")) {
          Navigator.pushAndRemoveUntil(
            context,
            MaterialPageRoute<Widget>(
              builder: (BuildContext hadesContext) =>
                  HadesTableView(hadesUriString),
            ),
                (Route<dynamic> hadesRoute) => false,
          );
        }
      }
    });
  }

  // --------------------------------------------------------------------------
  // localStorage + SharedPreferences: профиль устройства
  // --------------------------------------------------------------------------

  /// Обновляем app_data в localStorage И синхронно сохраняем JSON в SharedPreferences
  Future<void> _hadesUpdateLocalStorage() async {
    try {
      final Map<String, dynamic> hadesData =
      hadesDeviceProfileInstance.hadesAsMap(hadesFcmToken: hadesPushToken);

      final String hadesJson = jsonEncode(hadesData);

      // 1) В localStorage WebView
      await hadesWebViewController.evaluateJavascript(
        source: "localStorage.setItem('app_data', JSON.stringify($hadesJson));",
      );

      // 2) В SharedPreferences (чтобы при следующем запуске можно было восстановить)
      final SharedPreferences hadesPrefs = await SharedPreferences.getInstance();
      await hadesPrefs.setString('app_data', hadesJson);

      hadesVaultInstance.hadesLoggerInstance.hadesLogInfo(
          'app_data saved to localStorage & SharedPreferences: $hadesJson');
    } catch (e, st) {
      hadesVaultInstance.hadesLoggerInstance
          .hadesLogError('updateLocalStorage error: $e\n$st');
    }
  }

  /// Восстанавливаем app_data из SharedPreferences обратно в localStorage
  Future<void> _hadesRestoreAppDataFromPrefsToLocalStorage() async {
    try {
      final SharedPreferences hadesPrefs = await SharedPreferences.getInstance();
      final String? hadesSavedJson = hadesPrefs.getString('app_data');
      if (hadesSavedJson == null || hadesSavedJson.isEmpty) {
        return;
      }

      final String hadesJs =
          "localStorage.setItem('app_data', JSON.stringify($hadesSavedJson));";

      await hadesWebViewController.evaluateJavascript(source: hadesJs);

      hadesVaultInstance.hadesLoggerInstance.hadesLogInfo(
          'app_data restored from SharedPreferences to localStorage: $hadesSavedJson');
    } catch (e, st) {
      hadesVaultInstance.hadesLoggerInstance.hadesLogError(
          '_restoreAppDataFromPrefsToLocalStorage error: $e\n$st');
    }
  }

  // --------------------------------------------------------------------------
  // UserAgent / SafeArea helpers
  // --------------------------------------------------------------------------

  bool _hadesIsGoogleUrl(Uri uri) {
    final String hadesFull = uri.toString().toLowerCase();
    return hadesFull.contains('google');
  }

  Future<void> _hadesApplyUserAgent({String? hadesFullUa, String? hadesUaTail}) async {
    if (_hadesBaseUserAgent == null || _hadesBaseUserAgent!.trim().isEmpty) {
      try {
        final hadesUa = await hadesWebViewController.evaluateJavascript(
          source: "navigator.userAgent",
        );
        if (hadesUa is String && hadesUa.trim().isNotEmpty) {
          _hadesBaseUserAgent = hadesUa.trim();
          _hadesCurrentUserAgent = _hadesBaseUserAgent!;
          hadesDeviceProfileInstance.hadesBaseUserAgent = _hadesBaseUserAgent;
          hadesVaultInstance.hadesLoggerInstance
              .hadesLogInfo('Base User-Agent detected: $_hadesBaseUserAgent');
        }
      } catch (e) {
        hadesVaultInstance.hadesLoggerInstance
            .hadesLogWarn('Failed to get base userAgent from JS: $e');
      }
    }

    if (_hadesBaseUserAgent == null || _hadesBaseUserAgent!.trim().isEmpty) {
      hadesVaultInstance.hadesLoggerInstance
          .hadesLogWarn('Base User-Agent is null, skip UA update');
      return;
    }

    String hadesNewUa;
    if (hadesFullUa != null && hadesFullUa.trim().isNotEmpty) {
      hadesNewUa = hadesFullUa.trim();
    } else if (hadesUaTail != null && hadesUaTail.trim().isNotEmpty) {
      hadesNewUa = "${_hadesBaseUserAgent!}/${hadesUaTail.trim()}";
    } else {
      hadesNewUa = _hadesBaseUserAgent!;
    }

    _hadesServerUserAgent = hadesNewUa;
    hadesVaultInstance.hadesLoggerInstance
        .hadesLogInfo('Server UA calculated: $_hadesServerUserAgent');
  }

  Future<void> _hadesUpdateUserAgentFromServerPayload(
      Map<dynamic, dynamic> hadesRoot) async {
    String? hadesFullUa;
    String? hadesUaTail;

    final dynamic hadesContent = hadesRoot['content'];
    if (hadesContent is Map) {
      if (hadesContent['fullua'] != null &&
          hadesContent['fullua'].toString().trim().isNotEmpty) {
        hadesFullUa = hadesContent['fullua'].toString().trim();
      }
      if (hadesContent['uatail'] != null &&
          hadesContent['uatail'].toString().trim().isNotEmpty) {
        hadesUaTail = hadesContent['uatail'].toString().trim();
      }
    }

    if (hadesFullUa == null &&
        hadesRoot['fullua'] != null &&
        hadesRoot['fullua'].toString().trim().isNotEmpty) {
      hadesFullUa = hadesRoot['fullua'].toString().trim();
    }
    if (hadesUaTail == null &&
        hadesRoot['uatail'] != null &&
        hadesRoot['uatail'].toString().trim().isNotEmpty) {
      hadesUaTail = hadesRoot['uatail'].toString().trim();
    }

    if (hadesUaTail == null) {
      final dynamic hadesAdata = hadesRoot['adata'];
      if (hadesAdata is Map &&
          hadesAdata['uatail'] != null &&
          hadesAdata['uatail'].toString().trim().isNotEmpty) {
        hadesUaTail = hadesAdata['uatail'].toString().trim();
      }
    }

    await _hadesApplyUserAgent(hadesFullUa: hadesFullUa, hadesUaTail: hadesUaTail);
  }

  Future<void> _hadesApplyNormalUserAgentIfNeeded() async {
    if (_hadesIsInGoogleAuth) {
      hadesVaultInstance.hadesLoggerInstance.hadesLogInfo(
          'Skip normal UA apply because we are in Google auth');
      return;
    }

    final String hadesTargetUa =
        _hadesServerUserAgent ?? _hadesBaseUserAgent ?? 'random';

    if (hadesTargetUa == _hadesCurrentUserAgent) return;

    try {
      await hadesWebViewController.setSettings(
        settings: InAppWebViewSettings(userAgent: hadesTargetUa),
      );
      _hadesCurrentUserAgent = hadesTargetUa;
      debugPrint('[UA] NORMAL WEBVIEW USER AGENT: $_hadesCurrentUserAgent');
    } catch (e) {
      hadesVaultInstance.hadesLoggerInstance
          .hadesLogError('Error while setting UA "$hadesTargetUa": $e');
    }
  }

  Future<void> _hadesAddRandomToUserAgentForGoogle() async {
    const String hadesTargetUa = 'random';
    if (_hadesCurrentUserAgent == hadesTargetUa && _hadesIsInGoogleAuth) return;

    try {
      await hadesWebViewController.setSettings(
        settings: InAppWebViewSettings(userAgent: hadesTargetUa),
      );
      _hadesCurrentUserAgent = hadesTargetUa;
      _hadesIsInGoogleAuth = true;
      debugPrint('[UA] GOOGLE RANDOM USER AGENT: $_hadesCurrentUserAgent');
    } catch (e) {
      hadesVaultInstance.hadesLoggerInstance
          .hadesLogError('Error setting RANDOM UA for Google: $e');
    }
  }

  Future<void> _hadesRestoreUserAgentAfterGoogleIfNeeded() async {
    if (!_hadesIsInGoogleAuth) return;
    _hadesIsInGoogleAuth = false;
    await _hadesApplyNormalUserAgentIfNeeded();
  }

  // Хелпер для парсинга HEX‑цвета (общий для SafeArea и prefs)
  Color _hadesParseHexColor(String hadesHex,
      {Color hadesFallback = const Color(0xFF1A1A22)}) {
    String hadesValue = hadesHex.trim();
    if (hadesValue.startsWith('#')) hadesValue = hadesValue.substring(1);
    if (hadesValue.length == 6) hadesValue = 'FF$hadesValue';
    final hadesIntColor = int.tryParse(hadesValue, radix: 16);
    if (hadesIntColor == null) return hadesFallback;
    return Color(hadesIntColor);
  }

  // НОВОЕ: загрузка SafeArea из SharedPreferences при старте
  Future<void> _hadesLoadSafeAreaFromPrefs() async {
    try {
      final SharedPreferences hadesPrefs = await SharedPreferences.getInstance();
      final bool hadesEnabled =
          hadesPrefs.getBool(HadesSafeAreaEnabledKey) ?? false;
      final String hadesColorHex =
          hadesPrefs.getString(HadesSafeAreaColorKey) ?? '';

      Color hadesBg = Colors.black;
      if (hadesEnabled) {
        if (hadesColorHex.isNotEmpty) {
          hadesBg =
              _hadesParseHexColor(hadesColorHex, hadesFallback: const Color(0xFF1A1A22));
        } else {
          hadesBg = const Color(0xFF1A1A22);
        }
      }

      if (!mounted) return;

      setState(() {
        _hadesSafeAreaEnabled = hadesEnabled;
        _hadesSafeAreaBackgroundColor = hadesBg;
        hadesDeviceProfileInstance.hadesSafeAreaEnabled = hadesEnabled;
        hadesDeviceProfileInstance.hadesSafeAreaColor =
        hadesEnabled ? (hadesColorHex.isNotEmpty ? hadesColorHex : '#1A1A22') : '';
      });

      hadesVaultInstance.hadesLoggerInstance.hadesLogInfo(
          'SafeArea loaded from prefs: enabled=$hadesEnabled, color="$hadesColorHex"');
    } catch (e, st) {
      hadesVaultInstance.hadesLoggerInstance
          .hadesLogError('_loadSafeAreaFromPrefs error: $e\n$st');
    }
  }

  void _hadesUpdateSafeAreaFromServerPayload(Map<dynamic, dynamic> hadesRoot) {
    bool? hadesSafearea;
    String? hadesBgLightHex;
    String? hadesBgDarkHex;

    final dynamic hadesContent = hadesRoot['content'];
    if (hadesContent is Map) {
      if (hadesContent['safearea'] != null) {
        final dynamic hadesRaw = hadesContent['safearea'];
        if (hadesRaw is bool) {
          hadesSafearea = hadesRaw;
        } else if (hadesRaw is String) {
          final String hadesV = hadesRaw.toLowerCase().trim();
          if (hadesV == 'true' || hadesV == '1' || hadesV == 'yes') {
            hadesSafearea = true;
          }
          if (hadesV == 'false' || hadesV == '0' || hadesV == 'no') {
            hadesSafearea = false;
          }
        } else if (hadesRaw is num) {
          hadesSafearea = hadesRaw != 0;
        }
      }

      if (hadesContent['safearea_color'] != null &&
          hadesContent['safearea_color'].toString().trim().isNotEmpty) {
        hadesBgLightHex = hadesContent['safearea_color'].toString().trim();
        hadesBgDarkHex = hadesBgLightHex;
      }
    }

    final dynamic hadesAdata = hadesRoot['adata'];
    if (hadesAdata is Map) {
      if (hadesSafearea == null && hadesAdata['safearea'] != null) {
        final dynamic hadesRaw = hadesAdata['safearea'];
        if (hadesRaw is bool) {
          hadesSafearea = hadesRaw;
        } else if (hadesRaw is String) {
          final String hadesV = hadesRaw.toLowerCase().trim();
          if (hadesV == 'true' || hadesV == '1' || hadesV == 'yes') {
            hadesSafearea = true;
          }
          if (hadesV == 'false' || hadesV == '0' || hadesV == 'no') {
            hadesSafearea = false;
          }
        } else if (hadesRaw is num) {
          hadesSafearea = hadesRaw != 0;
        }
      }

      if (hadesAdata['bgsareaw'] != null &&
          hadesAdata['bgsareaw'].toString().trim().isNotEmpty) {
        hadesBgLightHex = hadesAdata['bgsareaw'].toString().trim();
      }
      if (hadesAdata['bgsareab'] != null &&
          hadesAdata['bgsareab'].toString().trim().isNotEmpty) {
        hadesBgDarkHex = hadesAdata['bgsareab'].toString().trim();
      }
    }

    if (hadesSafearea == null && hadesRoot['safearea'] != null) {
      final dynamic hadesRaw = hadesRoot['safearea'];
      if (hadesRaw is bool) {
        hadesSafearea = hadesRaw;
      } else if (hadesRaw is String) {
        final String hadesV = hadesRaw.toLowerCase().trim();
        if (hadesV == 'true' || hadesV == '1' || hadesV == 'yes') {
          hadesSafearea = true;
        }
        if (hadesV == 'false' || hadesV == '0' || hadesV == 'no') {
          hadesSafearea = false;
        }
      } else if (hadesRaw is num) {
        hadesSafearea = hadesRaw != 0;
      }
    }

    if (hadesSafearea == null) return;

    final Brightness hadesPlatformBrightness =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;

    String? hadesChosenHex;
    if (hadesPlatformBrightness == Brightness.light) {
      hadesChosenHex = hadesBgLightHex ?? hadesBgDarkHex;
    } else {
      hadesChosenHex = hadesBgDarkHex ?? hadesBgLightHex;
    }

    Color hadesBackground =
    hadesSafearea ? const Color(0xFF1A1A22) : Colors.black;

    if (hadesSafearea && hadesChosenHex != null && hadesChosenHex.isNotEmpty) {
      hadesBackground = _hadesParseHexColor(hadesChosenHex,
          hadesFallback: const Color(0xFF1A1A22));
    }

    setState(() {
      _hadesSafeAreaEnabled = hadesSafearea!;
      _hadesSafeAreaBackgroundColor = hadesBackground;
      hadesDeviceProfileInstance.hadesSafeAreaEnabled = hadesSafearea;
      hadesDeviceProfileInstance.hadesSafeAreaColor =
      hadesSafearea ? (hadesChosenHex ?? '#1A1A22') : '';
    });

    // НОВОЕ: сохраняем SafeArea в SharedPreferences при каждом обновлении
    () async {
      try {
        final SharedPreferences hadesPrefs =
            await SharedPreferences.getInstance();
        await hadesPrefs.setBool(HadesSafeAreaEnabledKey, hadesSafearea!);
        await hadesPrefs.setString(
          HadesSafeAreaColorKey,
          hadesDeviceProfileInstance.hadesSafeAreaColor ?? '',
        );
        hadesVaultInstance.hadesLoggerInstance.hadesLogInfo(
          'SafeArea saved to prefs: enabled=$hadesSafearea, color="${hadesDeviceProfileInstance.hadesSafeAreaColor}"',
        );
      } catch (e, st) {
        hadesVaultInstance.hadesLoggerInstance
            .hadesLogError('Error saving SafeArea to prefs: $e\n$st');
      }
    }();
  }

  // --------------------------------------------------------------------------
  // POPUP helpers
  // --------------------------------------------------------------------------

  InAppWebViewSettings _hadesPopupSettings() {
    return InAppWebViewSettings(
      javaScriptEnabled: true,
      disableDefaultErrorPage: true,
      mediaPlaybackRequiresUserGesture: false,
      allowsInlineMediaPlayback: true,
      allowsPictureInPictureMediaPlayback: true,
      useOnDownloadStart: true,
      javaScriptCanOpenWindowsAutomatically: true,
      useShouldOverrideUrlLoading: true,
      supportMultipleWindows: true,
      transparentBackground: false,
      thirdPartyCookiesEnabled: true,
      sharedCookiesEnabled: true,
      domStorageEnabled: true,
      databaseEnabled: true,
      cacheEnabled: true,
      mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
      allowsBackForwardNavigationGestures: true,
    );
  }

  void _hadesOpenPopup(CreateWindowAction hadesReq, {String? hadesUrlString}) {
    setState(() {
      _hadesPopupCreateAction = hadesReq;
      _hadesPopupUrl = (hadesUrlString != null && hadesUrlString.isNotEmpty)
          ? hadesUrlString
          : hadesReq.request.url?.toString();
      _hadesPopupCurrentUrl = _hadesPopupUrl;
      _hadesIsPopupVisible = true;
      _hadesPopupCanGoBack = false;
    });
  }

  void _hadesClosePopup() {
    setState(() {
      _hadesIsPopupVisible = false;
      _hadesPopupUrl = null;
      _hadesPopupCurrentUrl = null;
      _hadesPopupCreateAction = null;
      _hadesPopupCanGoBack = false;
      _hadesPopupWebViewController = null;
    });
  }

  Future<void> _hadesRefreshPopupCanGoBack() async {
    final InAppWebViewController? hadesController =
        _hadesPopupWebViewController;
    if (hadesController == null) {
      if (_hadesPopupCanGoBack && mounted) {
        setState(() {
          _hadesPopupCanGoBack = false;
        });
      }
      return;
    }
    try {
      final bool hadesCan = await hadesController.canGoBack();
      if (!mounted) return;
      if (hadesCan != _hadesPopupCanGoBack) {
        setState(() {
          _hadesPopupCanGoBack = hadesCan;
        });
      }
    } catch (_) {}
  }

  Future<void> _hadesHandlePopupBackPressed() async {
    final InAppWebViewController? hadesController =
        _hadesPopupWebViewController;
    if (hadesController == null) {
      _hadesClosePopup();
      return;
    }
    try {
      if (await hadesController.canGoBack()) {
        await hadesController.goBack();
        Future<void>.delayed(const Duration(milliseconds: 200), () {
          _hadesRefreshPopupCanGoBack();
        });
      } else {
        _hadesClosePopup();
      }
    } catch (_) {
      _hadesClosePopup();
    }
  }

  Widget _hadesBuildPopupOverlay() {
    if (!_hadesIsPopupVisible &&
        (_hadesPopupUrl == null && _hadesPopupCreateAction == null)) {
      return const SizedBox.shrink();
    }

    if (!_hadesIsPopupVisible ||
        (_hadesPopupUrl == null && _hadesPopupCreateAction == null)) {
      return const SizedBox.shrink();
    }

    return Positioned.fill(
      child: Container(
        color: Colors.black.withOpacity(0.96),
        child: Column(
          children: [
            SafeArea(
              bottom: false,
              child: Container(
                color: Colors.black,
                height: 48,
                child: Row(
                  children: [
                    if (_hadesPopupCanGoBack)
                      IconButton(
                        icon: const Icon(Icons.arrow_back, color: Colors.white),
                        onPressed: _hadesHandlePopupBackPressed,
                      )
                    else
                      IconButton(
                        icon: const Icon(Icons.close, color: Colors.white),
                        onPressed: _hadesClosePopup,
                      ),
                    const SizedBox(width: 8),
                  ],
                ),
              ),
            ),
            const Divider(height: 1, color: Colors.white24),
            Expanded(
              child: InAppWebView(
                windowId: _hadesPopupCreateAction?.windowId,
                initialUrlRequest:
                (_hadesPopupCreateAction?.windowId == null &&
                    _hadesPopupUrl != null)
                    ? URLRequest(url: WebUri(_hadesPopupUrl!))
                    : null,
                initialSettings: _hadesPopupSettings(),
                onWebViewCreated: (InAppWebViewController hadesController) async {
                  _hadesPopupWebViewController = hadesController;
                },
                onLoadStart: (hadesController, hadesUri) async {
                  if (hadesUri != null) {
                    setState(() {
                      _hadesPopupCurrentUrl = hadesUri.toString();
                    });
                  }
                  await _hadesRefreshPopupCanGoBack();
                },
                onPermissionRequest: (hadesController, hadesRequest) async {
                  return PermissionResponse(
                    resources: hadesRequest.resources,
                    action: PermissionResponseAction.GRANT,
                  );
                },
                onLoadStop: (hadesController, hadesUri) async {
                  if (hadesUri != null) {
                    setState(() {
                      _hadesPopupCurrentUrl = hadesUri.toString();
                    });
                  }
                  await _hadesRefreshPopupCanGoBack();
                },
                onUpdateVisitedHistory:
                    (hadesController, hadesUrl, hadesIsReload) async {
                  if (hadesUrl != null) {
                    setState(() {
                      _hadesPopupCurrentUrl = hadesUrl.toString();
                    });
                  }
                  await _hadesRefreshPopupCanGoBack();
                },
                shouldOverrideUrlLoading: (
                    InAppWebViewController hadesController,
                    NavigationAction hadesNav,
                    ) async {
                  final Uri? hadesUri = hadesNav.request.url;
                  if (hadesUri == null) {
                    return NavigationActionPolicy.ALLOW;
                  }

                  final String hadesScheme = hadesUri.scheme.toLowerCase();

                  if (HadesKit.hadesLooksLikeBareMail(hadesUri)) {
                    final Uri hadesMailto = HadesKit.hadesToMailto(hadesUri);
                    await HadesLinker.hadesOpen(
                        HadesKit.hadesGmailize(hadesMailto));
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (hadesScheme == 'mailto') {
                    await HadesLinker.hadesOpen(
                        HadesKit.hadesGmailize(hadesUri));
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (hadesScheme == 'tel') {
                    await launchUrl(
                      hadesUri,
                      mode: LaunchMode.externalApplication,
                    );
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (hadesIsBankScheme(hadesUri) ||
                      ((hadesScheme == 'http' || hadesScheme == 'https') &&
                          hadesIsBankDomain(hadesUri))) {
                    await hadesOpenBank(hadesUri);
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (hadesScheme != 'http' && hadesScheme != 'https') {
                    return NavigationActionPolicy.CANCEL;
                  }

                  return NavigationActionPolicy.ALLOW;
                },
                onCloseWindow: (hadesController) {
                  _hadesClosePopup();
                },
                onDownloadStartRequest: (hadesController, hadesReq) async {
                  await HadesLinker.hadesOpen(hadesReq.url);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  // --------------------------------------------------------------------------
  // UI
  // --------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    hadesBindPlatformNotificationTap();

    final bool hadesIsDark =
        MediaQuery.of(context).platformBrightness == Brightness.dark;

    final Color hadesBgColor = _hadesSafeAreaEnabled
        ? _hadesSafeAreaBackgroundColor
        : (hadesIsDark ? Colors.black : Colors.white);

    final Widget hadesWebView = InAppWebView(
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        disableDefaultErrorPage: true,
        mediaPlaybackRequiresUserGesture: false,
        allowsInlineMediaPlayback: true,
        allowsPictureInPictureMediaPlayback: true,
        useOnDownloadStart: true,
        javaScriptCanOpenWindowsAutomatically: true,
        useShouldOverrideUrlLoading: true,
        supportMultipleWindows: true,
      ),
      initialUrlRequest: URLRequest(
        url: WebUri(hadesCurrentUrl),
      ),
      onWebViewCreated: (InAppWebViewController hadesController) async {
        hadesWebViewController = hadesController;

        // Инициализация UA
        try {
          final hadesUa = await hadesController.evaluateJavascript(
            source: "navigator.userAgent",
          );
          if (hadesUa is String && hadesUa.trim().isNotEmpty) {
            _hadesBaseUserAgent = hadesUa.trim();
            _hadesCurrentUserAgent = _hadesBaseUserAgent!;
            hadesDeviceProfileInstance.hadesBaseUserAgent = _hadesBaseUserAgent;
            debugPrint('[UA] INITIAL: $_hadesBaseUserAgent');
          }
        } catch (e) {
          hadesVaultInstance.hadesLoggerInstance
              .hadesLogWarn('Failed to read navigator.userAgent: $e');
        }

        await _hadesApplyNormalUserAgentIfNeeded();

        // После создания WebView — актуализируем localStorage
        await _hadesUpdateLocalStorage();

        // Через 6 секунд после открытия экрана — восстановление app_data из SharedPreferences
        Future<void>.delayed(const Duration(seconds: 6), () async {
          if (!mounted) return;
          await _hadesRestoreAppDataFromPrefsToLocalStorage();
        });

        hadesWebViewController.addJavaScriptHandler(
          handlerName: 'onServerResponse',
          callback: (List<dynamic> hadesArgs) {
            hadesVaultInstance.hadesLoggerInstance
                .hadesLogInfo("JS Args: $hadesArgs");

            try {
              dynamic hadesFirst = hadesArgs.isNotEmpty ? hadesArgs[0] : null;

              if (hadesFirst is List && hadesFirst.isNotEmpty) {
                hadesFirst = hadesFirst.first;
              }

              if (hadesFirst is Map) {
                final Map<dynamic, dynamic> hadesRoot = hadesFirst;

                // safearea + userAgent из сервера
                _hadesUpdateSafeAreaFromServerPayload(hadesRoot);
                _hadesUpdateUserAgentFromServerPayload(hadesRoot);
                _hadesApplyNormalUserAgentIfNeeded();

                // При каждом ответе сервера можно обновлять localStorage
                _hadesUpdateLocalStorage();
              }

              try {
                return hadesArgs.reduce(
                        (dynamic hadesV, dynamic hadesE) => hadesV + hadesE);
              } catch (_) {
                return hadesArgs.toString();
              }
            } catch (e) {
              return hadesArgs.toString();
            }
          },
        );
      },
      onLoadStart: (
          InAppWebViewController hadesController,
          Uri? hadesUri,
          ) async {
        hadesStartLoadTimestamp = DateTime.now().millisecondsSinceEpoch;

        if (hadesUri != null) {
          if (_hadesIsGoogleUrl(hadesUri)) {
            await _hadesAddRandomToUserAgentForGoogle();
          } else {
            await _hadesRestoreUserAgentAfterGoogleIfNeeded();
            await _hadesApplyNormalUserAgentIfNeeded();
          }

          if (HadesKit.hadesLooksLikeBareMail(hadesUri)) {
            try {
              await hadesController.stopLoading();
            } catch (_) {}
            final Uri hadesMailto = HadesKit.hadesToMailto(hadesUri);
            await HadesLinker.hadesOpen(
              HadesKit.hadesGmailize(hadesMailto),
            );
            return;
          }

          // банки
          if (hadesIsBankScheme(hadesUri) ||
              ((hadesUri.scheme == 'http' || hadesUri.scheme == 'https') &&
                  hadesIsBankDomain(hadesUri))) {
            try {
              await hadesController.stopLoading();
            } catch (_) {}
            await hadesOpenBank(hadesUri);
            return;
          }

          final String hadesScheme = hadesUri.scheme.toLowerCase();
          if (hadesScheme != 'http' && hadesScheme != 'https') {
            try {
              await hadesController.stopLoading();
            } catch (_) {}
          }
        }
      },
      onLoadStop: (
          InAppWebViewController hadesController,
          Uri? hadesUri,
          ) async {
        await hadesController.evaluateJavascript(
          source: "console.log('Hello from Roulette JS!');",
        );

        setState(() {
          hadesCurrentUrl = hadesUri?.toString() ?? hadesCurrentUrl;
        });

        await _hadesRestoreUserAgentAfterGoogleIfNeeded();
        await _hadesApplyNormalUserAgentIfNeeded();

        // После полной загрузки страницы обновляем localStorage
        await _hadesUpdateLocalStorage();

        // И сразу тянем app_data из SharedPreferences в localStorage
        await _hadesRestoreAppDataFromPrefsToLocalStorage();

        Future<void>.delayed(const Duration(seconds: 20), () {
          hadesSendLoadedOnce();
        });
      },
      shouldOverrideUrlLoading: (
          InAppWebViewController hadesController,
          NavigationAction hadesNav,
          ) async {
        final Uri? hadesUri = hadesNav.request.url;
        if (hadesUri == null) {
          return NavigationActionPolicy.ALLOW;
        }

        if (_hadesIsGoogleUrl(hadesUri)) {
          await _hadesAddRandomToUserAgentForGoogle();
        } else {
          await _hadesRestoreUserAgentAfterGoogleIfNeeded();
          await _hadesApplyNormalUserAgentIfNeeded();
        }

        if (HadesKit.hadesLooksLikeBareMail(hadesUri)) {
          final Uri hadesMailto = HadesKit.hadesToMailto(hadesUri);
          await HadesLinker.hadesOpen(
            HadesKit.hadesGmailize(hadesMailto),
          );
          return NavigationActionPolicy.CANCEL;
        }

        final String hadesScheme = hadesUri.scheme.toLowerCase();

        if (hadesScheme == 'mailto') {
          await HadesLinker.hadesOpen(
            HadesKit.hadesGmailize(hadesUri),
          );
          return NavigationActionPolicy.CANCEL;
        }

        if (hadesIsBankScheme(hadesUri) ||
            ((hadesScheme == 'http' || hadesScheme == 'https') &&
                hadesIsBankDomain(hadesUri))) {
          await hadesOpenBank(hadesUri);
          return NavigationActionPolicy.CANCEL;
        }

        if (hadesScheme == 'tel') {
          await launchUrl(
            hadesUri,
            mode: LaunchMode.externalApplication,
          );
          return NavigationActionPolicy.CANCEL;
        }

        final String hadesHost = hadesUri.host.toLowerCase();
        final bool hadesIsSocial = hadesHost.endsWith('facebook.com') ||
            hadesHost.endsWith('instagram.com') ||
            hadesHost.endsWith('twitter.com') ||
            hadesHost.endsWith('x.com');

        if (hadesIsSocial) {
          await HadesLinker.hadesOpen(hadesUri);
          return NavigationActionPolicy.CANCEL;
        }

        if (hadesIsExternalDestination(hadesUri)) {
          final Uri hadesMapped = hadesMapExternalToHttp(hadesUri);
          await HadesLinker.hadesOpen(hadesMapped);
          return NavigationActionPolicy.CANCEL;
        }

        if (hadesScheme != 'http' && hadesScheme != 'https') {
          return NavigationActionPolicy.CANCEL;
        }

        return NavigationActionPolicy.ALLOW;
      },
      onCreateWindow: (
          InAppWebViewController hadesController,
          CreateWindowAction hadesReq,
          ) async {
        final Uri? hadesUrl = hadesReq.request.url;
        if (hadesUrl == null) return false;

        if (_hadesIsGoogleUrl(hadesUrl)) {
          await _hadesAddRandomToUserAgentForGoogle();
        } else {
          await _hadesRestoreUserAgentAfterGoogleIfNeeded();
          await _hadesApplyNormalUserAgentIfNeeded();
        }

        if (HadesKit.hadesLooksLikeBareMail(hadesUrl)) {
          final Uri hadesMail = HadesKit.hadesToMailto(hadesUrl);
          await HadesLinker.hadesOpen(
            HadesKit.hadesGmailize(hadesMail),
          );
          return false;
        }

        final String hadesScheme = hadesUrl.scheme.toLowerCase();

        if (hadesScheme == 'mailto') {
          await HadesLinker.hadesOpen(
            HadesKit.hadesGmailize(hadesUrl),
          );
          return false;
        }

        if (hadesIsBankScheme(hadesUrl) ||
            ((hadesScheme == 'http' || hadesScheme == 'https') &&
                hadesIsBankDomain(hadesUrl))) {
          await hadesOpenBank(hadesUrl);
          return false;
        }

        if (hadesScheme == 'tel') {
          await launchUrl(
            hadesUrl,
            mode: LaunchMode.externalApplication,
          );
          return false;
        }

        final String hadesHost = hadesUrl.host.toLowerCase();
        final bool hadesIsSocial = hadesHost.endsWith('facebook.com') ||
            hadesHost.endsWith('instagram.com') ||
            hadesHost.endsWith('twitter.com') ||
            hadesHost.endsWith('x.com');

        if (hadesIsSocial) {
          await HadesLinker.hadesOpen(hadesUrl);
          return false;
        }

        if (hadesIsExternalDestination(hadesUrl)) {
          final Uri hadesMapped = hadesMapExternalToHttp(hadesUrl);
          await HadesLinker.hadesOpen(hadesMapped);
          return false;
        }

        // popup-логика: всё, что осталось http/https — открываем во всплывающем WebView
        if (hadesScheme == 'http' || hadesScheme == 'https') {
          _hadesOpenPopup(hadesReq, hadesUrlString: hadesUrl.toString());
          return true; // говорим WebView, что создаём окно сами
        }

        return false;
      },
    );

    final Widget hadesBody = Stack(
      children: <Widget>[
        hadesWebView,
        if (hadesOverlayBusy)
          const Positioned.fill(
            child: ColoredBox(
              color: Colors.black87,
              child: Center(
                child: CircularProgressIndicator(),
              ),
            ),
          ),
        _hadesBuildPopupOverlay(),
      ],
    );

    final Widget hadesWrapped =
    _hadesSafeAreaEnabled ? SafeArea(child: hadesBody) : hadesBody;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
      child: Scaffold(
        backgroundColor: hadesBgColor,
        body: hadesWrapped,
      ),
    );
  }

  // ========================================================================
  // Внешние “столы” (протоколы/мессенджеры/соцсети)
  // ========================================================================

  bool hadesIsExternalDestination(Uri hadesUri) {
    final String hadesScheme = hadesUri.scheme.toLowerCase();
    if (hadesExternalSchemes.contains(hadesScheme)) {
      return true;
    }

    if (hadesScheme == 'http' || hadesScheme == 'https') {
      final String hadesHost = hadesUri.host.toLowerCase();
      if (hadesExternalHosts.contains(hadesHost)) {
        return true;
      }
      if (hadesHost.endsWith('t.me')) return true;
      if (hadesHost.endsWith('wa.me')) return true;
      if (hadesHost.endsWith('m.me')) return true;
      if (hadesHost.endsWith('signal.me')) return true;
      if (hadesHost.endsWith('facebook.com')) return true;
      if (hadesHost.endsWith('instagram.com')) return true;
      if (hadesHost.endsWith('twitter.com')) return true;
      if (hadesHost.endsWith('x.com')) return true;
    }

    return false;
  }

  Uri hadesMapExternalToHttp(Uri hadesUri) {
    final String hadesScheme = hadesUri.scheme.toLowerCase();

    if (hadesScheme == 'tg' || hadesScheme == 'telegram') {
      final Map<String, String> hadesQp = hadesUri.queryParameters;
      final String? hadesDomain = hadesQp['domain'];
      if (hadesDomain != null && hadesDomain.isNotEmpty) {
        return Uri.https('t.me', '/$hadesDomain', <String, String>{
          if (hadesQp['start'] != null) 'start': hadesQp['start']!,
        });
      }
      final String hadesPath = hadesUri.path.isNotEmpty ? hadesUri.path : '';
      return Uri.https(
        't.me',
        '/$hadesPath',
        hadesUri.queryParameters.isEmpty ? null : hadesUri.queryParameters,
      );
    }

    if (hadesScheme == 'whatsapp') {
      final Map<String, String> hadesQp = hadesUri.queryParameters;
      final String? hadesPhone = hadesQp['phone'];
      final String? hadesText = hadesQp['text'];
      if (hadesPhone != null && hadesPhone.isNotEmpty) {
        return Uri.https(
          'wa.me',
          '/${HadesKit.hadesDigitsOnly(hadesPhone)}',
          <String, String>{
            if (hadesText != null && hadesText.isNotEmpty) 'text': hadesText,
          },
        );
      }
      return Uri.https(
        'wa.me',
        '/',
        <String, String>{
          if (hadesText != null && hadesText.isNotEmpty) 'text': hadesText,
        },
      );
    }

    if (hadesScheme == 'bnl') {
      final String hadesNewPath = hadesUri.path.isNotEmpty ? hadesUri.path : '';
      return Uri.https(
        'bnl.com',
        '/$hadesNewPath',
        hadesUri.queryParameters.isEmpty ? null : hadesUri.queryParameters,
      );
    }

    return hadesUri;
  }

  Future<void> hadesSendLoadedOnce() async {
    if (hadesLoadedOnceSent) {
      debugPrint('Wheel Loaded already sent, skip');
      return;
    }

    final int hadesNow = DateTime.now().millisecondsSinceEpoch;

    await hadesPostStat(
      hadesEvent: 'Loaded',
      hadesTimeStart: hadesStartLoadTimestamp,
      hadesTimeFinish: hadesNow,
      hadesUrl: hadesCurrentUrl,
      hadesAppSid: hadesSpyInstance.hadesAppsFlyerUid,
      hadesFirstPageTs: hadesFirstPageTimestamp,
    );

    hadesLoadedOnceSent = true;
  }
}