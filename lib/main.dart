import 'dart:async';
import 'dart:convert';
import 'dart:io'
    show Platform, HttpHeaders, HttpClient, HttpClientRequest, HttpClientResponse;

import 'package:appsflyer_sdk/appsflyer_sdk.dart' as appsflyer_core;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show
    MethodChannel,
    SystemChrome,
    SystemUiOverlayStyle,
    MethodCall,
    VoidCallback;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:hades/pugishi.dart';
import 'package:http/http.dart' as http;

import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz_zone;

import 'assetload.dart';
import 'loading_screen.dart';

// ============================================================================
// Константы
// ============================================================================

const String hadesHabbitLoadedOnceKey = 'loaded_once';
const String hadesHabbitStatEndpoint = 'https://appstor.hadshabbit.space/stat';
const String hadesHabbitCachedFcmKey = 'cached_fcm';
const String hadesHabbitCachedDeepKey = 'cached_deep_push_uri';

const Set<String> hadesHabbitBankSchemes = {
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

const Set<String> hadesHabbitBankDomains = {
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
// OneLink / AppsFlyer домены — НЕ открывать во внешнем браузере
// ============================================================================

const Set<String> hadesHabbitOneLinkDomains = {
  'onelink.me',
  'app.appsflyer.com',
  'appsflyer.com',
  'af-link.com',
};

/// Проверяет, является ли URL ссылкой OneLink / AppsFlyer
bool hadesHabbitIsOneLinkUrl(Uri uri) {
  final String host = uri.host.toLowerCase();
  if (host.isEmpty) return false;

  for (final String domain in hadesHabbitOneLinkDomains) {
    final String d = domain.toLowerCase();
    if (host == d || host.endsWith('.$d')) {
      return true;
    }
  }
  return false;
}

// ============================================================================
// Лёгкие сервисы
// ============================================================================

class HadesHabbitLoggerService {
  static final HadesHabbitLoggerService hadesHabbitSharedInstance =
  HadesHabbitLoggerService._hadesHabbitInternalConstructor();

  HadesHabbitLoggerService._hadesHabbitInternalConstructor();

  factory HadesHabbitLoggerService() => hadesHabbitSharedInstance;

  final Connectivity hadesHabbitConnectivity = Connectivity();

  void hadesHabbitLogInfo(Object message) => print('[I] $message');
  void hadesHabbitLogWarn(Object message) => print('[W] $message');
  void hadesHabbitLogError(Object message) => print('[E] $message');
}

class HadesHabbitNetworkService {
  final HadesHabbitLoggerService hadesHabbitLogger = HadesHabbitLoggerService();

  Future<void> hadesHabbitPostJson(
      String url,
      Map<String, dynamic> data,
      ) async {
    try {
      await http.post(
        Uri.parse(url),
        headers: <String, String>{'Content-Type': 'application/json'},
        body: jsonEncode(data),
      );
    } catch (error) {
      hadesHabbitLogger.hadesHabbitLogError('postJson error: $error');
    }
  }
}

// ============================================================================
// Утилита: одновременное сохранение JSON в localStorage и SharedPreferences
// ============================================================================

Future<void> hadesHabbitSaveJsonToLocalStorageAndPrefs({
  required InAppWebViewController? controller,
  required String key,
  required Map<String, dynamic> data,
}) async {
  final String jsonString = jsonEncode(data);

  if (controller != null) {
    try {
      await controller.evaluateJavascript(
        source: "localStorage.setItem('$key', JSON.stringify($jsonString));",
      );
    } catch (e, st) {
      HadesHabbitLoggerService().hadesHabbitLogError(
          'hadesHabbitSaveJsonToLocalStorageAndPrefs localStorage error: $e\n$st');
    }
  }

  try {
    final SharedPreferences hadesHabbitPrefs = await SharedPreferences.getInstance();
    await hadesHabbitPrefs.setString(key, jsonString);
  } catch (e, st) {
    HadesHabbitLoggerService().hadesHabbitLogError(
        'hadesHabbitSaveJsonToLocalStorageAndPrefs prefs error: $e\n$st');
  }
}

// ============================================================================
// Профиль устройства
// ============================================================================

class HadesHabbitDeviceProfile {
  String? hadesHabbitDeviceId;
  String? hadesHabbitSessionId = '';
  String? hadesHabbitPlatformName;
  String? hadesHabbitOsVersion;
  String? hadesHabbitAppVersion;
  String? hadesHabbitLanguageCode;
  String? hadesHabbitTimezoneName;
  bool hadesHabbitPushEnabled = false;

  bool hadesHabbitSafeAreaEnabled = false;
  String? hadesHabbitSafeAreaColor;

  bool hadesHabbitSafeCasher = false;

  String? hadesHabbitBaseUserAgent;

  Map<String, dynamic>? hadesHabbitLastPushData;

  Map<String, dynamic>? hadesHabbitSavels;

  Future<void> hadesHabbitInitialize() async {
    final DeviceInfoPlugin hadesHabbitDeviceInfoPlugin = DeviceInfoPlugin();

    if (Platform.isAndroid) {
      final AndroidDeviceInfo hadesHabbitAndroidInfo =
      await hadesHabbitDeviceInfoPlugin.androidInfo;
      hadesHabbitDeviceId = hadesHabbitAndroidInfo.id;
      hadesHabbitPlatformName = 'android';
      hadesHabbitOsVersion = hadesHabbitAndroidInfo.version.release;
    } else if (Platform.isIOS) {
      final IosDeviceInfo hadesHabbitIosInfo = await hadesHabbitDeviceInfoPlugin.iosInfo;
      hadesHabbitDeviceId = hadesHabbitIosInfo.identifierForVendor;
      hadesHabbitPlatformName = 'ios';
      hadesHabbitOsVersion = hadesHabbitIosInfo.systemVersion;
    }

    final PackageInfo hadesHabbitPackageInfo = await PackageInfo.fromPlatform();
    hadesHabbitAppVersion = hadesHabbitPackageInfo.version;
    hadesHabbitLanguageCode = Platform.localeName.split('_').first;
    hadesHabbitTimezoneName = tz_zone.local.name;
    hadesHabbitSessionId = 'test-${DateTime.now().millisecondsSinceEpoch}';
  }

  Map<String, dynamic> hadesHabbitToMap({String? fcmToken}) => <String, dynamic>{
    'fcm_token': fcmToken ?? 'missing_token',
    'device_id': hadesHabbitDeviceId ?? 'missing_id',
    'app_name': 'hadshabbit',
    'instance_id': hadesHabbitSessionId ?? 'missing_session',
    'platform': hadesHabbitPlatformName ?? 'missing_system',
    'os_version': hadesHabbitOsVersion ?? 'missing_build',
    'app_version': '1.4.1' ?? 'missing_app',
    'language': hadesHabbitLanguageCode ?? 'en',
    'timezone': hadesHabbitTimezoneName ?? 'UTC',
    'push_enabled': hadesHabbitPushEnabled,
    'safe_area_native': hadesHabbitSafeAreaEnabled,
    'useragent': hadesHabbitBaseUserAgent ?? 'unknown_useragent',
    'savels': hadesHabbitSavels ?? <String, dynamic>{},
    'fpscashier': hadesHabbitSafeCasher,
  };
}

// ============================================================================
// AppsFlyer Spy
// ============================================================================

class HadesHabbitAnalyticsSpyService {
  appsflyer_core.AppsFlyerOptions? hadesHabbitAppsFlyerOptions;
  appsflyer_core.AppsflyerSdk? hadesHabbitAppsFlyerSdk;

  String hadesHabbitAppsFlyerUid = '';
  String hadesHabbitAppsFlyerData = '';

  Map<String, dynamic>? hadesHabbitAppsFlyerOneLinkData;

  void hadesHabbitStartTracking({VoidCallback? onUpdate}) {
    final appsflyer_core.AppsFlyerOptions hadesHabbitConfig =
    appsflyer_core.AppsFlyerOptions(
      afDevKey: 'qsBLmy7dAXDQhowM8V3ca4',
      appId: '6786319576',
      showDebug: true,
      timeToWaitForATTUserAuthorization: 0,
    );

    hadesHabbitAppsFlyerOptions = hadesHabbitConfig;
    hadesHabbitAppsFlyerSdk = appsflyer_core.AppsflyerSdk(hadesHabbitConfig);

    hadesHabbitAppsFlyerSdk?.initSdk(
      registerConversionDataCallback: true,
      registerOnAppOpenAttributionCallback: true,
      registerOnDeepLinkingCallback: true,
    );

    hadesHabbitAppsFlyerSdk?.startSDK(
      onSuccess: () =>
          HadesHabbitLoggerService().hadesHabbitLogInfo('HadesHabbitAnalyticsSpy started'),
      onError: (int code, String msg) => HadesHabbitLoggerService()
          .hadesHabbitLogError('HadesHabbitAnalyticsSpy error $code: $msg'),
    );

    hadesHabbitAppsFlyerSdk?.onInstallConversionData((dynamic value) {
      hadesHabbitAppsFlyerData = value.toString();
      onUpdate?.call();
    });

    hadesHabbitAppsFlyerSdk?.getAppsFlyerUID().then((dynamic value) {
      hadesHabbitAppsFlyerUid = value.toString();
      onUpdate?.call();
    });
  }

  void hadesHabbitSetOneLinkData(Map<String, dynamic> data) {
    hadesHabbitAppsFlyerOneLinkData = data;
    HadesHabbitLoggerService()
        .hadesHabbitLogInfo('HadesHabbitAnalyticsSpyService: OneLink data updated: $data');
  }
}

// ============================================================================
// FCM фон
// ============================================================================

@pragma('vm:entry-point')
Future<void> hadesHabbitFcmBackgroundHandler(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();

  HadesHabbitLoggerService().hadesHabbitLogInfo('bg-fcm: ${message.messageId}');
  HadesHabbitLoggerService().hadesHabbitLogInfo('bg-data: ${message.data}');

  final dynamic hadesHabbitLink = message.data['uri'];
  if (hadesHabbitLink != null) {
    try {
      final SharedPreferences hadesHabbitPrefs = await SharedPreferences.getInstance();
      await hadesHabbitPrefs.setString(
        hadesHabbitCachedDeepKey,
        hadesHabbitLink.toString(),
      );
    } catch (e) {
      HadesHabbitLoggerService().hadesHabbitLogError('bg-fcm save deep failed: $e');
    }
  }
}

// ============================================================================
// FCM Bridge — токен
// ============================================================================

class HadesHabbitFcmBridge {
  final HadesHabbitLoggerService hadesHabbitLogger = HadesHabbitLoggerService();

  static const MethodChannel _hadesHabbitTokenChannel =
  MethodChannel('com.example.fcm/token');

  String? hadesHabbitToken;
  final List<void Function(String)> hadesHabbitTokenWaiters =
  <void Function(String)>[];

  String? get hadesHabbitFcmToken => hadesHabbitToken;

  Timer? _hadesHabbitRequestTimer;
  int _hadesHabbitRequestAttempts = 0;
  final int _hadesHabbitMaxAttempts = 10;

  HadesHabbitFcmBridge() {
    _hadesHabbitTokenChannel.setMethodCallHandler((MethodCall hadesHabbitCall) async {
      if (hadesHabbitCall.method == 'setToken') {
        final String hadesHabbitTokenString = hadesHabbitCall.arguments as String;
        hadesHabbitLogger.hadesHabbitLogInfo(
            'HadesHabbitFcmBridge: got token from native channel = $hadesHabbitTokenString');
        if (hadesHabbitTokenString.isNotEmpty) {
          hadesHabbitSetToken(hadesHabbitTokenString);
        }
      }
    });

    hadesHabbitRestoreToken();
    _hadesHabbitRequestNativeToken();
    _hadesHabbitStartRequestTimer();
  }

  Future<void> _hadesHabbitRequestNativeToken() async {
    try {
      hadesHabbitLogger.hadesHabbitLogInfo('HadesHabbitFcmBridge: request native getToken()');
      final String? token =
      await _hadesHabbitTokenChannel.invokeMethod<String>('getToken');
      if (token != null && token.isNotEmpty) {
        hadesHabbitLogger.hadesHabbitLogInfo(
            'HadesHabbitFcmBridge: native getToken() returns $token');
        hadesHabbitSetToken(token);
      } else {
        hadesHabbitLogger.hadesHabbitLogWarn(
            'HadesHabbitFcmBridge: native getToken() returned empty');
      }
    } catch (e) {
      hadesHabbitLogger.hadesHabbitLogWarn('HadesHabbitFcmBridge: getToken invoke error: $e');
    }
  }

  void _hadesHabbitStartRequestTimer() {
    _hadesHabbitRequestTimer?.cancel();
    _hadesHabbitRequestAttempts = 0;

    _hadesHabbitRequestTimer = Timer.periodic(const Duration(seconds: 5), (Timer t) async {
      if ((hadesHabbitToken ?? '').isNotEmpty) {
        hadesHabbitLogger.hadesHabbitLogInfo(
            'HadesHabbitFcmBridge: token already set, stop request timer');
        t.cancel();
        return;
      }

      if (_hadesHabbitRequestAttempts >= _hadesHabbitMaxAttempts) {
        hadesHabbitLogger.hadesHabbitLogWarn(
            'HadesHabbitFcmBridge: max getToken attempts reached, stop timer');
        t.cancel();
        return;
      }

      _hadesHabbitRequestAttempts++;
      hadesHabbitLogger.hadesHabbitLogInfo(
          'HadesHabbitFcmBridge: retry getToken() attempt #$_hadesHabbitRequestAttempts');
      await _hadesHabbitRequestNativeToken();
    });
  }

  Future<void> hadesHabbitRestoreToken() async {
    try {
      final SharedPreferences hadesHabbitPrefs = await SharedPreferences.getInstance();
      final String? hadesHabbitCachedToken =
      hadesHabbitPrefs.getString(hadesHabbitCachedFcmKey);
      if (hadesHabbitCachedToken != null && hadesHabbitCachedToken.isNotEmpty) {
        hadesHabbitLogger.hadesHabbitLogInfo(
            'HadesHabbitFcmBridge: restored cached token = $hadesHabbitCachedToken');
        hadesHabbitSetToken(hadesHabbitCachedToken, notify: false);
      }
    } catch (e) {
      hadesHabbitLogger.hadesHabbitLogError('hadesHabbitRestoreToken error: $e');
    }
  }

  Future<void> hadesHabbitPersistToken(String newToken) async {
    try {
      final SharedPreferences hadesHabbitPrefs = await SharedPreferences.getInstance();
      await hadesHabbitPrefs.setString(hadesHabbitCachedFcmKey, newToken);
    } catch (e) {
      hadesHabbitLogger.hadesHabbitLogError('hadesHabbitPersistToken error: $e');
    }
  }

  void hadesHabbitSetToken(
      String newToken, {
        bool notify = true,
      }) {
    hadesHabbitToken = newToken;
    hadesHabbitPersistToken(newToken);

    if (notify) {
      for (final void Function(String) hadesHabbitCallback
      in List<void Function(String)>.from(hadesHabbitTokenWaiters)) {
        try {
          hadesHabbitCallback(newToken);
        } catch (error) {
          hadesHabbitLogger.hadesHabbitLogWarn('fcm waiter error: $error');
        }
      }
      hadesHabbitTokenWaiters.clear();
    }
  }

  Future<void> hadesHabbitWaitForToken(
      Function(String token) hadesHabbitOnToken,
      ) async {
    try {
      await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      if ((hadesHabbitToken ?? '').isNotEmpty) {
        hadesHabbitOnToken(hadesHabbitToken!);
        return;
      }

      hadesHabbitTokenWaiters.add(hadesHabbitOnToken);
    } catch (error) {
      hadesHabbitLogger.hadesHabbitLogError('hadesHabbitWaitForToken error: $error');
    }
  }

  void dispose() {
    _hadesHabbitRequestTimer?.cancel();
  }
}

// ============================================================================
// Splash / Hall
// ============================================================================

class HadesHabbitHall extends StatefulWidget {
  const HadesHabbitHall({Key? key}) : super(key: key);

  @override
  State<HadesHabbitHall> createState() => _HadesHabbitHallState();
}

class _HadesHabbitHallState extends State<HadesHabbitHall> {
  final HadesHabbitFcmBridge hadesHabbitFcmBridgeInstance = HadesHabbitFcmBridge();
  bool hadesHabbitNavigatedOnce = false;
  Timer? hadesHabbitFallbackTimer;

  @override
  void initState() {
    super.initState();

    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.black,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
    ));

    hadesHabbitFcmBridgeInstance.hadesHabbitWaitForToken((String hadesHabbitToken) {
      hadesHabbitGoToHarbor(hadesHabbitToken);
    });

    hadesHabbitFallbackTimer = Timer(
      const Duration(seconds: 8),
          () => hadesHabbitGoToHarbor(''),
    );
  }

  void hadesHabbitGoToHarbor(String hadesHabbitSignal) {
    if (hadesHabbitNavigatedOnce) return;
    hadesHabbitNavigatedOnce = true;
    hadesHabbitFallbackTimer?.cancel();

    Navigator.pushReplacement(
      context,
      MaterialPageRoute<Widget>(
        builder: (BuildContext context) => HadesHabbitHarbor(hadesHabbitSignal: hadesHabbitSignal),
      ),
    );
  }

  @override
  void dispose() {
    hadesHabbitFallbackTimer?.cancel();
    hadesHabbitFcmBridgeInstance.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Center(
          child: LoadingScreen(),
        ),
      ),
    );
  }
}

// ============================================================================
// ViewModel + Courier
// ============================================================================

class HadesHabbitBosunViewModel {
  final HadesHabbitDeviceProfile hadesHabbitDeviceProfileInstance;
  final HadesHabbitAnalyticsSpyService hadesHabbitAnalyticsSpyInstance;

  HadesHabbitBosunViewModel({
    required this.hadesHabbitDeviceProfileInstance,
    required this.hadesHabbitAnalyticsSpyInstance,
  });

  Map<String, dynamic> hadesHabbitDeviceMap(String? fcmToken) =>
      hadesHabbitDeviceProfileInstance.hadesHabbitToMap(fcmToken: fcmToken);

  Map<String, dynamic> hadesHabbitAppsFlyerPayload(
      String? token, {
        String? deepLink,
      }) {
    final Map<String, dynamic> onelinkData =
        hadesHabbitAnalyticsSpyInstance.hadesHabbitAppsFlyerOneLinkData ??
            <String, dynamic>{};

    return <String, dynamic>{
      'content': <String, dynamic>{
        'af_data': hadesHabbitAnalyticsSpyInstance.hadesHabbitAppsFlyerData,
        'af_id': hadesHabbitAnalyticsSpyInstance.hadesHabbitAppsFlyerUid,
        'fb_app_name': 'hadshabbit',
        'app_name': 'hadshabbit',
        'onelink': onelinkData,
        'bundle_identifier': 'com.hadeshabbit.hhabhade.hades',
        'app_version': '1.4.1',
        'apple_id': '6786319576',
        'fcm_token': token ?? 'no_token',
        'device_id': hadesHabbitDeviceProfileInstance.hadesHabbitDeviceId ?? 'no_device',
        'instance_id':
        hadesHabbitDeviceProfileInstance.hadesHabbitSessionId ?? 'no_instance',
        'platform': hadesHabbitDeviceProfileInstance.hadesHabbitPlatformName ?? 'no_type',
        'os_version': hadesHabbitDeviceProfileInstance.hadesHabbitOsVersion ?? 'no_os',
        'language': hadesHabbitDeviceProfileInstance.hadesHabbitLanguageCode ?? 'en',
        'timezone': hadesHabbitDeviceProfileInstance.hadesHabbitTimezoneName ?? 'UTC',
        'push_enabled': hadesHabbitDeviceProfileInstance.hadesHabbitPushEnabled,
        'useruid': hadesHabbitAnalyticsSpyInstance.hadesHabbitAppsFlyerUid,
        'safearea': hadesHabbitDeviceProfileInstance.hadesHabbitSafeAreaEnabled,
        'safearea_color':
        hadesHabbitDeviceProfileInstance.hadesHabbitSafeAreaColor ?? '',
        'useragent':
        hadesHabbitDeviceProfileInstance.hadesHabbitBaseUserAgent ?? 'unknown_useragent',
        'push':
        hadesHabbitDeviceProfileInstance.hadesHabbitLastPushData ?? <String, dynamic>{},
        'deep': deepLink,
        'fpscashier': hadesHabbitDeviceProfileInstance.hadesHabbitSafeCasher,
      },
    };
  }
}

class HadesHabbitCourierService {
  final HadesHabbitBosunViewModel hadesHabbitBosun;
  final InAppWebViewController? Function() hadesHabbitGetWebViewController;

  HadesHabbitCourierService({
    required this.hadesHabbitBosun,
    required this.hadesHabbitGetWebViewController,
  });

  Future<InAppWebViewController?> _hadesHabbitWaitForController({
    Duration timeout = const Duration(seconds: 10),
    Duration interval = const Duration(milliseconds: 200),
  }) async {
    final HadesHabbitLoggerService logger = HadesHabbitLoggerService();
    final DateTime start = DateTime.now();

    while (DateTime.now().difference(start) < timeout) {
      final InAppWebViewController? c = hadesHabbitGetWebViewController();
      if (c != null) {
        return c;
      }
      await Future<void>.delayed(interval);
    }

    logger.hadesHabbitLogWarn('_hadesHabbitWaitForController: timeout, controller is still null');
    return null;
  }

  Future<void> hadesHabbitPutDeviceToLocalStorage(String? token) async {
    final InAppWebViewController? hadesHabbitController = await _hadesHabbitWaitForController();
    if (hadesHabbitController == null) return;

    final Map<String, dynamic> hadesHabbitMap = hadesHabbitBosun.hadesHabbitDeviceMap(token);
    HadesHabbitLoggerService().hadesHabbitLogInfo("applocal (${jsonEncode(hadesHabbitMap)});");

    await hadesHabbitSaveJsonToLocalStorageAndPrefs(
      controller: hadesHabbitController,
      key: 'app_data',
      data: hadesHabbitMap,
    );
  }

  Future<void> hadesHabbitSendRawToPage(
      String? token, {
        String? deepLink,
      }) async {
    final InAppWebViewController? hadesHabbitController = await _hadesHabbitWaitForController();
    if (hadesHabbitController == null) return;

    final Map<String, dynamic> hadesHabbitPayload =
    hadesHabbitBosun.hadesHabbitAppsFlyerPayload(token, deepLink: deepLink);

    final String hadesHabbitJsonString = jsonEncode(hadesHabbitPayload);

    HadesHabbitLoggerService().hadesHabbitLogInfo('SendRawData: $hadesHabbitJsonString');

    final String jsSafeJson = jsonEncode(hadesHabbitJsonString);
    final String jsCode = 'sendRawData($jsSafeJson);';

    try {
      await hadesHabbitController.evaluateJavascript(source: jsCode);
    } catch (e, st) {
      HadesHabbitLoggerService()
          .hadesHabbitLogError('hadesHabbitSendRawToPage evaluateJavascript error: $e\n$st');
    }
  }
}

// ============================================================================
// Статистика
// ============================================================================

Future<String> hadesHabbitResolveFinalUrl(
    String startUrl, {
      int maxHops = 10,
    }) async {
  final HttpClient hadesHabbitHttpClient = HttpClient();

  try {
    Uri hadesHabbitCurrentUri = Uri.parse(startUrl);

    for (int hadesHabbitIndex = 0; hadesHabbitIndex < maxHops; hadesHabbitIndex++) {
      final HttpClientRequest hadesHabbitRequest =
      await hadesHabbitHttpClient.getUrl(hadesHabbitCurrentUri);
      hadesHabbitRequest.followRedirects = false;
      final HttpClientResponse hadesHabbitResponse = await hadesHabbitRequest.close();

      if (hadesHabbitResponse.isRedirect) {
        final String? hadesHabbitLocationHeader =
        hadesHabbitResponse.headers.value(HttpHeaders.locationHeader);
        if (hadesHabbitLocationHeader == null || hadesHabbitLocationHeader.isEmpty) {
          break;
        }

        final Uri hadesHabbitNextUri = Uri.parse(hadesHabbitLocationHeader);
        hadesHabbitCurrentUri = hadesHabbitNextUri.hasScheme
            ? hadesHabbitNextUri
            : hadesHabbitCurrentUri.resolveUri(hadesHabbitNextUri);
        continue;
      }

      return hadesHabbitCurrentUri.toString();
    }

    return hadesHabbitCurrentUri.toString();
  } catch (error) {
    print('hadesHabbitResolveFinalUrl error: $error');
    return startUrl;
  } finally {
    hadesHabbitHttpClient.close(force: true);
  }
}

Future<void> hadesHabbitPostStat({
  required String event,
  required int timeStart,
  required String url,
  required int timeFinish,
  required String appSid,
  int? firstPageLoadTs,
}) async {
  try {
    final String hadesHabbitResolvedUrl = await hadesHabbitResolveFinalUrl(url);

    final Map<String, dynamic> hadesHabbitPayload = <String, dynamic>{
      'event': event,
      'timestart': timeStart,
      'timefinsh': timeFinish,
      'url': hadesHabbitResolvedUrl,
      'appleID': '6758657360',
      'open_count': '$appSid/$timeStart',
    };

    print('hadesHabbitPostStat $hadesHabbitPayload');

    final http.Response hadesHabbitResponse = await http.post(
      Uri.parse('$hadesHabbitStatEndpoint/$appSid'),
      headers: <String, String>{
        'Content-Type': 'application/json',
      },
      body: jsonEncode(hadesHabbitPayload),
    );

    print(
        'hadesHabbitPostStat resp=${hadesHabbitResponse.statusCode} body=${hadesHabbitResponse.body}');
  } catch (error) {
    print('hadesHabbitPostStat error: $error');
  }
}

// ============================================================================
// Открытие неизвестных кастомных схем (otpauth, otpauth-migration и т.п.)
// во внешнем приложении
// ============================================================================

Future<bool> hadesHabbitTryOpenUnknownSchemeExternally(Uri uri) async {
  try {
    final bool can = await canLaunchUrl(uri);
    if (!can) {
      print('hadesHabbitTryOpenUnknownSchemeExternally: no handler for $uri');
      return false;
    }
    final bool ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    print('hadesHabbitTryOpenUnknownSchemeExternally: launched=$ok uri=$uri');
    return ok;
  } catch (e) {
    print('hadesHabbitTryOpenUnknownSchemeExternally error: $e; uri=$uri');
    return false;
  }
}

bool hadesHabbitIsCancelledLoadError({String? description, dynamic type}) {
  final String desc = (description ?? '').toLowerCase();
  final String typeString = (type?.toString() ?? '').toLowerCase();
  return desc.contains('-999') ||
      desc.contains('cancelled') ||
      desc.contains('canceled') ||
      typeString.contains('cancelled') ||
      typeString.contains('canceled');
}

// ============================================================================
// Банковские утилиты
// ============================================================================

bool hadesHabbitIsBankScheme(Uri uri) {
  final String scheme = uri.scheme.toLowerCase();
  return hadesHabbitBankSchemes.contains(scheme);
}

bool hadesHabbitIsBankDomain(Uri uri) {
  final String host = uri.host.toLowerCase();
  if (host.isEmpty) return false;

  for (final String bank in hadesHabbitBankDomains) {
    final String bankHost = bank.toLowerCase();
    if (host == bankHost || host.endsWith('.$bankHost')) {
      return true;
    }
  }
  return false;
}

Future<bool> hadesHabbitOpenBank(Uri uri) async {
  try {
    if (hadesHabbitIsBankScheme(uri)) {
      final bool ok = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      return ok;
    }

    if ((uri.scheme == 'http' || uri.scheme == 'https') &&
        hadesHabbitIsBankDomain(uri)) {
      final bool ok = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      return ok;
    }
  } catch (e) {
    print('hadesHabbitOpenBank error: $e; url=$uri');
  }
  return false;
}

// ============================================================================
// Главный WebView — Harbor
// ============================================================================

class HadesHabbitHarbor extends StatefulWidget {
  final String? hadesHabbitSignal;

  const HadesHabbitHarbor({super.key, required this.hadesHabbitSignal});

  @override
  State<HadesHabbitHarbor> createState() => _HadesHabbitHarborState();
}

class _HadesHabbitHarborState extends State<HadesHabbitHarbor> with WidgetsBindingObserver {
  InAppWebViewController? hadesHabbitWebViewController;

  InAppWebViewController? hadesHabbitPopupWebViewController;
  bool _hadesHabbitIsPopupVisible = false;
  String? _hadesHabbitPopupUrl;
  CreateWindowAction? _hadesHabbitPopupCreateAction;

  bool _hadesHabbitPopupCanGoBack = false;
  String? _hadesHabbitPopupCurrentUrl;

  bool _hadesHabbitIsOpeningExternalNewTab = false;
  final Set<String> _hadesHabbitHandledNewTabUrls = <String>{};

  Timer? _hadesHabbitParentInstallTimer;
  Timer? _hadesHabbitPopupInstallTimer;

  final String hadesHabbitHomeUrl = 'https://appstor.hadshabbit.space/';

  int hadesHabbitWebViewKeyCounter = 0;
  DateTime? hadesHabbitSleepAt;
  bool hadesHabbitVeilVisible = false;
  double hadesHabbitWarmProgress = 0.0;
  late Timer hadesHabbitWarmTimer;
  final int hadesHabbitWarmSeconds = 6;
  bool hadesHabbitCoverVisible = true;

  bool hadesHabbitLoadedOnceSent = false;
  int? hadesHabbitFirstPageTimestamp;

  HadesHabbitCourierService? hadesHabbitCourier;
  HadesHabbitBosunViewModel? hadesHabbitBosunInstance;

  String hadesHabbitCurrentUrl = '';
  int hadesHabbitStartLoadTimestamp = 0;

  final HadesHabbitDeviceProfile hadesHabbitDeviceProfileInstance = HadesHabbitDeviceProfile();
  final HadesHabbitAnalyticsSpyService hadesHabbitAnalyticsSpyInstance =
  HadesHabbitAnalyticsSpyService();

  final Set<String> hadesHabbitSpecialSchemes = <String>{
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

  final Set<String> hadesHabbitExternalHosts = <String>{
    't.me',
    'telegram.me',
    'telegram.dog',
    'wa.me',
    'api.whatsapp.com',
    'chat.whatsapp.com',
    'm.me',
    'signal.me',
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

  String? hadesHabbitDeepLinkFromPush;

  String? _hadesHabbitBaseUserAgent;
  String _hadesHabbitCurrentUserAgent = "";
  String? _hadesHabbitCurrentUrl;

  String? _hadesHabbitServerUserAgent;

  bool _hadesHabbitSafeAreaEnabled = false;
  Color _hadesHabbitSafeAreaBackgroundColor = const Color(0xFF000000);

  bool _hadesHabbitStartupSendRawDone = false;

  String? _hadesHabbitPendingLoadedJs;

  bool _hadesHabbitLoadedJsExecutedOnce = false;

  bool _hadesHabbitIsInGoogleAuth = false;

  List<String> _hadesHabbitButtonWhitelist = <String>[];
  bool _hadesHabbitShowBackButton = false;

  bool _hadesHabbitBackButtonHiddenAfterTap = false;

  bool _hadesHabbitIsCurrentlyOnGoogle = false;

  static const MethodChannel _hadesHabbitAppsFlyerDeepLinkChannel =
  MethodChannel('appsflyer_deeplink_channel');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    hadesHabbitFirstPageTimestamp = DateTime.now().millisecondsSinceEpoch;
    _hadesHabbitCurrentUrl = hadesHabbitHomeUrl;

    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() {
          hadesHabbitCoverVisible = false;
        });
      }
    });

    Future<void>.delayed(const Duration(seconds: 7), () {
      if (!mounted) return;
      setState(() {
        hadesHabbitVeilVisible = true;
      });
    });

    _hadesHabbitBindPushChannelFromAppDelegate();
    _hadesHabbitBindAppsFlyerDeepLinkChannel();
    hadesHabbitBootHarbor();
  }

  bool _hadesHabbitIsAboutBlankUrl(String? value) {
    final String u = (value ?? '').trim().toLowerCase();
    return u.isEmpty || u == 'about:blank' || u.startsWith('about:blank');
  }

  bool _hadesHabbitIsAboutBlankUri(Uri? uri) => _hadesHabbitIsAboutBlankUrl(uri?.toString());

  void _hadesHabbitBindAppsFlyerDeepLinkChannel() {
    _hadesHabbitAppsFlyerDeepLinkChannel.setMethodCallHandler(
          (MethodCall call) async {
        if (call.method == 'onDeepLink') {
          try {
            final dynamic args = call.arguments;

            Map<String, dynamic> payload;

            print(" Data Deepl link ${args.toString()}");
            if (args is Map) {
              payload = Map<String, dynamic>.from(args as Map);
            } else if (args is String) {
              payload = jsonDecode(args) as Map<String, dynamic>;
            } else {
              payload = <String, dynamic>{'raw': args.toString()};
            }

            HadesHabbitLoggerService().hadesHabbitLogInfo(
              'AppsFlyer onDeepLink from iOS: $payload',
            );

            final dynamic raw = payload['raw'];
            if (raw is Map) {
              final Map<String, dynamic> normalized =
              Map<String, dynamic>.from(raw as Map);

              print("One Link Data $normalized");
              hadesHabbitAnalyticsSpyInstance.hadesHabbitSetOneLinkData(normalized);

              _hadesHabbitHandleOneLinkDeepNavigation(normalized);
            } else {
              hadesHabbitAnalyticsSpyInstance.hadesHabbitSetOneLinkData(payload);
              _hadesHabbitHandleOneLinkDeepNavigation(payload);
            }
          } catch (e, st) {
            HadesHabbitLoggerService()
                .hadesHabbitLogError('Error in onDeepLink handler: $e\n$st');
          }
        }
      },
    );
  }

  void _hadesHabbitHandleOneLinkDeepNavigation(Map<String, dynamic> data) {
    try {
      String? targetUrl;

      if (data.containsKey('deep_link_value') &&
          data['deep_link_value'] != null) {
        final String dlv = data['deep_link_value'].toString().trim();
        if (dlv.startsWith('http://') || dlv.startsWith('https://')) {
          targetUrl = dlv;
        }
      }

      if (targetUrl == null &&
          data.containsKey('af_dp') &&
          data['af_dp'] != null) {
        final String afDp = data['af_dp'].toString().trim();
        if (afDp.startsWith('http://') || afDp.startsWith('https://')) {
          targetUrl = afDp;
        }
      }

      if (targetUrl == null &&
          data.containsKey('link') &&
          data['link'] != null) {
        final String link = data['link'].toString().trim();
        if (link.startsWith('http://') || link.startsWith('https://')) {
          targetUrl = link;
        }
      }

      if (targetUrl == null &&
          data.containsKey('clickURL') &&
          data['clickURL'] != null) {
        final String clickUrl = data['clickURL'].toString().trim();
        if (clickUrl.startsWith('http://') || clickUrl.startsWith('https://')) {
          targetUrl = clickUrl;
        }
      }

      if (targetUrl != null && targetUrl.isNotEmpty) {
        HadesHabbitLoggerService().hadesHabbitLogInfo(
            'OneLink deep navigation: loading $targetUrl in WebView');
        hadesHabbitDeepLinkFromPush = targetUrl;

        Future<void>.delayed(const Duration(milliseconds: 500), () {
          hadesHabbitNavigateToUri(targetUrl!);
        });
      } else {
        HadesHabbitLoggerService().hadesHabbitLogInfo(
            'OneLink deep navigation: no target URL found in data, '
                'sending data to page via sendRawData');
      }
    } catch (e, st) {
      HadesHabbitLoggerService()
          .hadesHabbitLogError('_hadesHabbitHandleOneLinkDeepNavigation error: $e\n$st');
    }
  }

  void _hadesHabbitBindPushChannelFromAppDelegate() {
    const MethodChannel pushChannel = MethodChannel('com.example.fcm/push');

    pushChannel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'setPushData') {
        try {
          Map<String, dynamic> pushData;
          if (call.arguments is Map) {
            pushData = Map<String, dynamic>.from(call.arguments);
            print("Get Push Data $pushData");
          } else if (call.arguments is String) {
            pushData =
            jsonDecode(call.arguments as String) as Map<String, dynamic>;
          } else {
            pushData = <String, dynamic>{'raw': call.arguments.toString()};
          }

          HadesHabbitLoggerService()
              .hadesHabbitLogInfo('Got push data from AppDelegate: $pushData');

          hadesHabbitDeviceProfileInstance.hadesHabbitLastPushData = pushData;

          final dynamic uriRaw = pushData['uri'] ?? pushData['deep_link'];
          if (uriRaw != null && uriRaw.toString().isNotEmpty) {
            final String u = uriRaw.toString();
            hadesHabbitDeepLinkFromPush = u;
            await hadesHabbitSaveCachedDeep(u);
          }
        } catch (e, st) {
          HadesHabbitLoggerService()
              .hadesHabbitLogError('setPushData handler error: $e\n$st');
        }
      }
    });
  }

  bool _hadesHabbitIsGoogleUrl(Uri uri) {
    final String full = uri.toString().toLowerCase();
    return full.contains('google.com') ||
        full.contains('accounts.google.') ||
        full.contains('googleusercontent.com') ||
        full.contains('gstatic.com');
  }

  Future<void> _hadesHabbitApplyGoogleUserAgent() async {
    if (hadesHabbitWebViewController == null) return;

    const String googleUa = 'random';

    if (_hadesHabbitCurrentUserAgent == googleUa) {
      HadesHabbitLoggerService()
          .hadesHabbitLogInfo('[UA] Already set to "random" for Google, skip');
      return;
    }

    HadesHabbitLoggerService()
        .hadesHabbitLogInfo('[UA] Applying GOOGLE User-Agent: $googleUa');

    try {
      await hadesHabbitWebViewController!.setSettings(
        settings: InAppWebViewSettings(userAgent: googleUa),
      );
      _hadesHabbitCurrentUserAgent = googleUa;
      _hadesHabbitIsCurrentlyOnGoogle = true;
      print('[UA] GOOGLE WEBVIEW USER AGENT: $_hadesHabbitCurrentUserAgent');
    } catch (e) {
      HadesHabbitLoggerService()
          .hadesHabbitLogError('Error setting Google User-Agent: $e');
    }
  }

  Future<void> _hadesHabbitApplyGoogleUserAgentForPopup() async {
    if (hadesHabbitPopupWebViewController == null) return;

    const String googleUa = 'random';

    HadesHabbitLoggerService()
        .hadesHabbitLogInfo('[UA] Applying GOOGLE User-Agent to POPUP: $googleUa');

    try {
      await hadesHabbitPopupWebViewController!.setSettings(
        settings: InAppWebViewSettings(userAgent: googleUa),
      );
      print('[UA] GOOGLE POPUP USER AGENT: $googleUa');
    } catch (e) {
      HadesHabbitLoggerService()
          .hadesHabbitLogError('Error setting Google User-Agent for popup: $e');
    }
  }

  Future<void> _hadesHabbitUpdateUserAgentFromServerPayload(
      Map<dynamic, dynamic> root) async {
    String? fullua;
    String? uatail;

    final dynamic content = root['content'];
    if (content is Map) {
      if (content['fullua'] != null &&
          content['fullua'].toString().trim().isNotEmpty) {
        fullua = content['fullua'].toString().trim();
      }
      if (content['uatail'] != null &&
          content['uatail'].toString().trim().isNotEmpty) {
        uatail = content['uatail'].toString().trim();
      }
    }

    if (fullua == null &&
        root['fullua'] != null &&
        root['fullua'].toString().trim().isNotEmpty) {
      fullua = root['fullua'].toString().trim();
    }
    if (uatail == null &&
        root['uatail'] != null &&
        root['uatail'].toString().trim().isNotEmpty) {
      uatail = root['uatail'].toString().trim();
    }

    if (uatail == null) {
      final dynamic adata = root['adata'];
      if (adata is Map &&
          adata['uatail'] != null &&
          adata['uatail'].toString().trim().isNotEmpty) {
        uatail = adata['uatail'].toString().trim();
      }
    }

    await _hadesHabbitApplyUserAgent(fullua: fullua, uatail: uatail);
  }

  Future<void> _hadesHabbitApplyUserAgent({String? fullua, String? uatail}) async {
    if (hadesHabbitWebViewController == null) return;

    if (_hadesHabbitBaseUserAgent == null || _hadesHabbitBaseUserAgent!.trim().isEmpty) {
      try {
        final ua = await hadesHabbitWebViewController!.evaluateJavascript(
          source: "navigator.userAgent",
        );
        if (ua is String && ua.trim().isNotEmpty) {
          _hadesHabbitBaseUserAgent = ua.trim();
          _hadesHabbitCurrentUserAgent = _hadesHabbitBaseUserAgent!;
          hadesHabbitDeviceProfileInstance.hadesHabbitBaseUserAgent = _hadesHabbitBaseUserAgent;
          HadesHabbitLoggerService()
              .hadesHabbitLogInfo('Base User-Agent detected: $_hadesHabbitBaseUserAgent');
        }
      } catch (e) {
        HadesHabbitLoggerService()
            .hadesHabbitLogWarn('Failed to get base userAgent from JS: $e');
      }
    }

    if (_hadesHabbitBaseUserAgent == null || _hadesHabbitBaseUserAgent!.trim().isEmpty) {
      HadesHabbitLoggerService()
          .hadesHabbitLogWarn('Base User-Agent is still null/empty, skip UA update');
      return;
    }

    HadesHabbitLoggerService().hadesHabbitLogInfo(
        'Server UA payload: fullua="$fullua", uatail="$uatail", base="$_hadesHabbitBaseUserAgent"');

    String newUa;
    if (fullua != null && fullua.trim().isNotEmpty) {
      newUa = fullua.trim();
    } else if (uatail != null && uatail.trim().isNotEmpty) {
      newUa = "${_hadesHabbitBaseUserAgent!}/${uatail.trim()}";
    } else {
      newUa = "${_hadesHabbitBaseUserAgent!}";
    }

    _hadesHabbitServerUserAgent = newUa;
    HadesHabbitLoggerService()
        .hadesHabbitLogInfo('Server UA calculated and stored: $_hadesHabbitServerUserAgent');
  }

  Future<void> _hadesHabbitApplyNormalUserAgentIfNeeded() async {
    if (hadesHabbitWebViewController == null) return;

    if (_hadesHabbitIsCurrentlyOnGoogle) {
      HadesHabbitLoggerService().hadesHabbitLogInfo(
          '[UA] Currently on Google page, keeping "random" UA');
      return;
    }

    final String targetUa = _hadesHabbitServerUserAgent ?? _hadesHabbitBaseUserAgent ?? 'random';

    if (targetUa == _hadesHabbitCurrentUserAgent) {
      HadesHabbitLoggerService()
          .hadesHabbitLogInfo('Normal UA unchanged, keeping: $_hadesHabbitCurrentUserAgent');
      return;
    }

    HadesHabbitLoggerService()
        .hadesHabbitLogInfo('Applying NORMAL WebView User-Agent: $targetUa');

    try {
      await hadesHabbitWebViewController!.setSettings(
        settings: InAppWebViewSettings(userAgent: targetUa),
      );
      _hadesHabbitCurrentUserAgent = targetUa;
      print('[UA] NORMAL WEBVIEW USER AGENT: $_hadesHabbitCurrentUserAgent');
    } catch (e) {
      HadesHabbitLoggerService()
          .hadesHabbitLogError('Error while setting normal User-Agent "$targetUa": $e');
    }
  }

  Future<void> _hadesHabbitSwitchUserAgentForUrl(Uri? uri) async {
    if (uri == null) return;

    if (_hadesHabbitIsGoogleUrl(uri)) {
      _hadesHabbitIsCurrentlyOnGoogle = true;
      await _hadesHabbitApplyGoogleUserAgent();
    } else {
      if (_hadesHabbitIsCurrentlyOnGoogle) {
        _hadesHabbitIsCurrentlyOnGoogle = false;
      }
      await _hadesHabbitApplyNormalUserAgentIfNeeded();
    }
  }

  Future<void> hadesHabbitPrintJsUserAgent() async {
    if (hadesHabbitWebViewController == null) return;

    try {
      final ua = await hadesHabbitWebViewController!.evaluateJavascript(
        source: "navigator.userAgent",
      );

      if (ua is String) {
        print('[JS UA] navigator.userAgent = $ua');
      } else {
        print('[JS UA] navigator.userAgent (non-string) = $ua');
      }
    } catch (e, st) {
      print('Error reading navigator.userAgent: $e\n$st');
    }
  }

  Future<void> hadesHabbitDebugPrintCurrentUserAgent() async {
    HadesHabbitLoggerService()
        .hadesHabbitLogInfo('[STATE UA] _hadesHabbitCurrentUserAgent = $_hadesHabbitCurrentUserAgent');
    await hadesHabbitPrintJsUserAgent();
  }

  Future<void> hadesHabbitLoadLoadedFlag() async {
    final SharedPreferences hadesHabbitPrefs = await SharedPreferences.getInstance();
    hadesHabbitLoadedOnceSent = hadesHabbitPrefs.getBool(hadesHabbitLoadedOnceKey) ?? false;
  }

  Future<void> hadesHabbitSaveLoadedFlag() async {
    final SharedPreferences hadesHabbitPrefs = await SharedPreferences.getInstance();
    await hadesHabbitPrefs.setBool(hadesHabbitLoadedOnceKey, true);
    hadesHabbitLoadedOnceSent = true;
  }

  Future<void> hadesHabbitLoadCachedDeep() async {
    try {
      final SharedPreferences hadesHabbitPrefs = await SharedPreferences.getInstance();
      final String? hadesHabbitCached = hadesHabbitPrefs.getString(hadesHabbitCachedDeepKey);
      if ((hadesHabbitCached ?? '').isNotEmpty) {
        hadesHabbitDeepLinkFromPush = hadesHabbitCached;
      }
    } catch (_) {}
  }

  Future<void> hadesHabbitSaveCachedDeep(String uri) async {
    try {
      final SharedPreferences hadesHabbitPrefs = await SharedPreferences.getInstance();
      await hadesHabbitPrefs.setString(hadesHabbitCachedDeepKey, uri);
    } catch (_) {}
  }

  Future<void> hadesHabbitSendLoadedOnce({
    required String url,
    required int timestart,
  }) async {
    if (hadesHabbitLoadedOnceSent) return;

    final int hadesHabbitNow = DateTime.now().millisecondsSinceEpoch;

    await hadesHabbitPostStat(
      event: 'Loaded',
      timeStart: timestart,
      timeFinish: hadesHabbitNow,
      url: url,
      appSid: hadesHabbitAnalyticsSpyInstance.hadesHabbitAppsFlyerUid,
      firstPageLoadTs: hadesHabbitFirstPageTimestamp,
    );

    await hadesHabbitSaveLoadedFlag();
  }

  void hadesHabbitBootHarbor() {
    hadesHabbitStartWarmProgress();
    hadesHabbitWireFcmHandlers();
    hadesHabbitAnalyticsSpyInstance.hadesHabbitStartTracking(
      onUpdate: () => setState(() {}),
    );
    hadesHabbitBindNotificationTap();
    hadesHabbitPrepareDeviceProfile();
  }

  void hadesHabbitWireFcmHandlers() {
    FirebaseMessaging.onMessage.listen((RemoteMessage hadesHabbitMessage) async {
      final dynamic hadesHabbitLink = hadesHabbitMessage.data['uri'];
      if (hadesHabbitLink != null) {
        final String hadesHabbitUri = hadesHabbitLink.toString();
        hadesHabbitDeepLinkFromPush = hadesHabbitUri;
        await hadesHabbitSaveCachedDeep(hadesHabbitUri);
      } else {
        hadesHabbitResetHomeAfterDelay();
      }
    });

    FirebaseMessaging.onMessageOpenedApp
        .listen((RemoteMessage hadesHabbitMessage) async {
      final dynamic hadesHabbitLink = hadesHabbitMessage.data['uri'];
      if (hadesHabbitLink != null) {
        final String hadesHabbitUri = hadesHabbitLink.toString();
        hadesHabbitDeepLinkFromPush = hadesHabbitUri;
        await hadesHabbitSaveCachedDeep(hadesHabbitUri);

        hadesHabbitNavigateToUri(hadesHabbitUri);

        await hadesHabbitPushDeviceInfo();
        await hadesHabbitPushAppsFlyerData();
      } else {
        hadesHabbitResetHomeAfterDelay();
      }
    });
  }

  void hadesHabbitBindNotificationTap() {
    MethodChannel('com.example.fcm/notification')
        .setMethodCallHandler((MethodCall call) async {
      if (call.method == 'onNotificationTap') {
        final Map<String, dynamic> hadesHabbitPayload =
        Map<String, dynamic>.from(call.arguments);
        final String? hadesHabbitUriRaw = hadesHabbitPayload['uri']?.toString();

        if (hadesHabbitUriRaw != null &&
            hadesHabbitUriRaw.isNotEmpty &&
            !hadesHabbitUriRaw.contains('Нет URI')) {
          final String hadesHabbitUri = hadesHabbitUriRaw;
          hadesHabbitDeepLinkFromPush = hadesHabbitUri;
          await hadesHabbitSaveCachedDeep(hadesHabbitUri);

          if (!context.mounted) return;

          Navigator.pushAndRemoveUntil(
            context,
            MaterialPageRoute<Widget>(
              builder: (BuildContext context) => HadesTableView(hadesHabbitUri),
            ),
                (Route<dynamic> route) => false,
          );

          await hadesHabbitPushDeviceInfo();
          await hadesHabbitPushAppsFlyerData();
        }
      }
    });
  }

  Future<void> hadesHabbitPrepareDeviceProfile() async {
    try {
      await hadesHabbitDeviceProfileInstance.hadesHabbitInitialize();

      final FirebaseMessaging hadesHabbitMessaging = FirebaseMessaging.instance;
      final NotificationSettings hadesHabbitSettings =
      await hadesHabbitMessaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      hadesHabbitDeviceProfileInstance.hadesHabbitPushEnabled =
          hadesHabbitSettings.authorizationStatus ==
              AuthorizationStatus.authorized ||
              hadesHabbitSettings.authorizationStatus ==
                  AuthorizationStatus.provisional;

      await hadesHabbitLoadLoadedFlag();
      await hadesHabbitLoadCachedDeep();

      hadesHabbitBosunInstance = HadesHabbitBosunViewModel(
        hadesHabbitDeviceProfileInstance: hadesHabbitDeviceProfileInstance,
        hadesHabbitAnalyticsSpyInstance: hadesHabbitAnalyticsSpyInstance,
      );

      hadesHabbitCourier = HadesHabbitCourierService(
        hadesHabbitBosun: hadesHabbitBosunInstance!,
        hadesHabbitGetWebViewController: () => hadesHabbitWebViewController,
      );
    } catch (error) {
      HadesHabbitLoggerService().hadesHabbitLogError('prepareDeviceProfile fail: $error');
    }
  }

  void hadesHabbitNavigateToUri(String link) async {
    try {
      await hadesHabbitWebViewController?.loadUrl(
        urlRequest: URLRequest(url: WebUri(link)),
      );
    } catch (error) {
      HadesHabbitLoggerService().hadesHabbitLogError('navigate error: $error');
    }
  }

  void hadesHabbitResetHomeAfterDelay() {
    Future<void>.delayed(const Duration(seconds: 3), () {
      try {
        hadesHabbitWebViewController?.loadUrl(
          urlRequest: URLRequest(url: WebUri(hadesHabbitHomeUrl)),
        );
      } catch (_) {}
    });
  }

  String? _hadesHabbitResolveTokenForShip() {
    if (widget.hadesHabbitSignal != null && widget.hadesHabbitSignal!.isNotEmpty) {
      return widget.hadesHabbitSignal;
    }
    return null;
  }

  Future<void> _hadesHabbitSendAllDataToPageTwice() async {
    await hadesHabbitPushDeviceInfo();

    Future<void>.delayed(const Duration(seconds: 6), () async {
      await hadesHabbitPushDeviceInfo();
      await hadesHabbitPushAppsFlyerData();
    });
  }

  Future<void> hadesHabbitPushDeviceInfo() async {
    final String? hadesHabbitToken = _hadesHabbitResolveTokenForShip();

    try {
      await hadesHabbitCourier?.hadesHabbitPutDeviceToLocalStorage(hadesHabbitToken);
    } catch (error) {
      HadesHabbitLoggerService().hadesHabbitLogError('pushDeviceInfo error: $error');
    }
  }

  Future<void> hadesHabbitPushAppsFlyerData() async {
    final String? hadesHabbitToken = _hadesHabbitResolveTokenForShip();

    try {
      await hadesHabbitCourier?.hadesHabbitSendRawToPage(
        hadesHabbitToken,
        deepLink: hadesHabbitDeepLinkFromPush,
      );
    } catch (error) {
      HadesHabbitLoggerService().hadesHabbitLogError('pushAppsFlyerData error: $error');
    }
  }

  void hadesHabbitStartWarmProgress() {
    int hadesHabbitTick = 0;
    hadesHabbitWarmProgress = 0.0;

    hadesHabbitWarmTimer =
        Timer.periodic(const Duration(milliseconds: 100), (Timer timer) {
          if (!mounted) return;

          setState(() {
            hadesHabbitTick++;
            hadesHabbitWarmProgress = hadesHabbitTick / (hadesHabbitWarmSeconds * 10);

            if (hadesHabbitWarmProgress >= 1.0) {
              hadesHabbitWarmProgress = 1.0;
              hadesHabbitWarmTimer.cancel();
            }
          });
        });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      hadesHabbitSleepAt = DateTime.now();
    }

    if (state == AppLifecycleState.resumed) {
      if (Platform.isIOS && hadesHabbitSleepAt != null) {
        final DateTime hadesHabbitNow = DateTime.now();
        final Duration hadesHabbitDrift = hadesHabbitNow.difference(hadesHabbitSleepAt!);

        if (hadesHabbitDrift > const Duration(minutes: 25)) {
          hadesHabbitReboardHarbor();
        }
      }
      hadesHabbitSleepAt = null;
    }
  }

  void hadesHabbitReboardHarbor() {
    if (!mounted) return;

    WidgetsBinding.instance.addPostFrameCallback((Duration _) {
      if (!mounted) return;

      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute<Widget>(
          builder: (BuildContext context) =>
              HadesHabbitHarbor(hadesHabbitSignal: widget.hadesHabbitSignal),
        ),
            (Route<dynamic> route) => false,
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    hadesHabbitWarmTimer.cancel();

    _hadesHabbitParentInstallTimer?.cancel();
    _hadesHabbitPopupInstallTimer?.cancel();

    hadesHabbitWebViewController = null;
    hadesHabbitPopupWebViewController = null;

    super.dispose();
  }

  bool hadesHabbitIsBareEmail(Uri uri) {
    final String hadesHabbitScheme = uri.scheme;
    if (hadesHabbitScheme.isNotEmpty) return false;
    final String hadesHabbitRaw = uri.toString();
    return hadesHabbitRaw.contains('@') && !hadesHabbitRaw.contains(' ');
  }

  Uri hadesHabbitToMailto(Uri uri) {
    final String hadesHabbitFull = uri.toString();
    final List<String> hadesHabbitParts = hadesHabbitFull.split('?');
    final String hadesHabbitEmail = hadesHabbitParts.first;
    final Map<String, String> hadesHabbitQueryParams = hadesHabbitParts.length > 1
        ? Uri.splitQueryString(hadesHabbitParts[1])
        : <String, String>{};

    return Uri(
      scheme: 'mailto',
      path: hadesHabbitEmail,
      queryParameters: hadesHabbitQueryParams.isEmpty ? null : hadesHabbitQueryParams,
    );
  }

  Future<bool> hadesHabbitOpenMailExternal(Uri mailto) async {
    try {
      final String scheme = mailto.scheme.toLowerCase();
      final String path = mailto.path.toLowerCase();

      HadesHabbitLoggerService().hadesHabbitLogInfo(
          'hadesHabbitOpenMailExternal: scheme=$scheme path=$path uri=$mailto');

      if (scheme != 'mailto') {
        final bool ok = await launchUrl(
          mailto,
          mode: LaunchMode.externalApplication,
        );
        HadesHabbitLoggerService()
            .hadesHabbitLogInfo('hadesHabbitOpenMailExternal: non-mailto result=$ok');
        return ok;
      }

      final bool can = await canLaunchUrl(mailto);
      HadesHabbitLoggerService()
          .hadesHabbitLogInfo('hadesHabbitOpenMailExternal: canLaunchUrl(mailto) = $can');

      if (can) {
        final bool ok = await launchUrl(
          mailto,
          mode: LaunchMode.externalApplication,
        );
        HadesHabbitLoggerService()
            .hadesHabbitLogInfo('hadesHabbitOpenMailExternal: externalApplication result=$ok');
        if (ok) return true;
      }

      HadesHabbitLoggerService().hadesHabbitLogWarn(
          'hadesHabbitOpenMailExternal: no native handler for mailto, fallback to Gmail Web');
      final Uri hadesHabbitGmailUri = hadesHabbitGmailizeMailto(mailto);
      final bool webOk = await hadesHabbitOpenWeb(hadesHabbitGmailUri);
      HadesHabbitLoggerService()
          .hadesHabbitLogInfo('hadesHabbitOpenMailExternal: Gmail Web fallback result=$webOk');
      return webOk;
    } catch (e, st) {
      HadesHabbitLoggerService()
          .hadesHabbitLogError('hadesHabbitOpenMailExternal error: $e\n$st; url=$mailto');
      return false;
    }
  }

  Future<bool> hadesHabbitOpenMailWeb(Uri mailto) async {
    final Uri hadesHabbitGmailUri = hadesHabbitGmailizeMailto(mailto);
    return hadesHabbitOpenWeb(hadesHabbitGmailUri);
  }

  Uri hadesHabbitGmailizeMailto(Uri mailUri) {
    final Map<String, String> hadesHabbitQueryParams = mailUri.queryParameters;

    final Map<String, String> hadesHabbitParams = <String, String>{
      'view': 'cm',
      'fs': '1',
      if (mailUri.path.isNotEmpty) 'to': mailUri.path,
      if ((hadesHabbitQueryParams['subject'] ?? '').isNotEmpty)
        'su': hadesHabbitQueryParams['subject']!,
      if ((hadesHabbitQueryParams['body'] ?? '').isNotEmpty)
        'body': hadesHabbitQueryParams['body']!,
      if ((hadesHabbitQueryParams['cc'] ?? '').isNotEmpty)
        'cc': hadesHabbitQueryParams['cc']!,
      if ((hadesHabbitQueryParams['bcc'] ?? '').isNotEmpty)
        'bcc': hadesHabbitQueryParams['bcc']!,
    };

    return Uri.https('mail.google.com', '/mail/', hadesHabbitParams);
  }

  bool hadesHabbitIsPlatformLink(Uri uri) {
    final String hadesHabbitScheme = uri.scheme.toLowerCase();
    if (hadesHabbitSpecialSchemes.contains(hadesHabbitScheme)) {
      return true;
    }

    if (hadesHabbitScheme == 'http' || hadesHabbitScheme == 'https') {
      final String hadesHabbitHost = uri.host.toLowerCase();

      if (hadesHabbitExternalHosts.contains(hadesHabbitHost)) {
        return true;
      }

      if (hadesHabbitHost.endsWith('t.me')) return true;
      if (hadesHabbitHost.endsWith('wa.me')) return true;
      if (hadesHabbitHost.endsWith('m.me')) return true;
      if (hadesHabbitHost.endsWith('signal.me')) return true;
      if (hadesHabbitHost.endsWith('facebook.com')) return true;
      if (hadesHabbitHost.endsWith('instagram.com')) return true;
      if (hadesHabbitHost.endsWith('twitter.com')) return true;
      if (hadesHabbitHost.endsWith('x.com')) return true;
    }

    return false;
  }

  String hadesHabbitDigitsOnly(String source) =>
      source.replaceAll(RegExp(r'[^0-9+]'), '');

  Uri hadesHabbitHttpizePlatformUri(Uri uri) {
    final String hadesHabbitScheme = uri.scheme.toLowerCase();

    if (hadesHabbitScheme == 'tg' || hadesHabbitScheme == 'telegram') {
      final Map<String, String> hadesHabbitQp = uri.queryParameters;
      final String? hadesHabbitDomain = hadesHabbitQp['domain'];

      if (hadesHabbitDomain != null && hadesHabbitDomain.isNotEmpty) {
        return Uri.https(
          't.me',
          '/$hadesHabbitDomain',
          <String, String>{
            if (hadesHabbitQp['start'] != null) 'start': hadesHabbitQp['start']!,
          },
        );
      }

      final String hadesHabbitPath = uri.path.isNotEmpty ? uri.path : '';

      return Uri.https(
        't.me',
        '/$hadesHabbitPath',
        uri.queryParameters.isEmpty ? null : uri.queryParameters,
      );
    }

    if ((hadesHabbitScheme == 'http' || hadesHabbitScheme == 'https') &&
        uri.host.toLowerCase().endsWith('t.me')) {
      return uri;
    }

    if (hadesHabbitScheme == 'viber') {
      return uri;
    }

    if (hadesHabbitScheme == 'whatsapp') {
      final Map<String, String> hadesHabbitQp = uri.queryParameters;
      final String? hadesHabbitPhone = hadesHabbitQp['phone'];
      final String? hadesHabbitText = hadesHabbitQp['text'];

      if (hadesHabbitPhone != null && hadesHabbitPhone.isNotEmpty) {
        return Uri.https(
          'wa.me',
          '/${hadesHabbitDigitsOnly(hadesHabbitPhone)}',
          <String, String>{
            if (hadesHabbitText != null && hadesHabbitText.isNotEmpty) 'text': hadesHabbitText,
          },
        );
      }

      return Uri.https(
        'wa.me',
        '/',
        <String, String>{
          if (hadesHabbitText != null && hadesHabbitText.isNotEmpty) 'text': hadesHabbitText,
        },
      );
    }

    if ((hadesHabbitScheme == 'http' || hadesHabbitScheme == 'https') &&
        (uri.host.toLowerCase().endsWith('wa.me') ||
            uri.host.toLowerCase().endsWith('whatsapp.com'))) {
      return uri;
    }

    if (hadesHabbitScheme == 'skype') {
      return uri;
    }

    if (hadesHabbitScheme == 'fb-messenger') {
      final String hadesHabbitPath =
      uri.pathSegments.isNotEmpty ? uri.pathSegments.join('/') : '';
      final Map<String, String> hadesHabbitQp = uri.queryParameters;

      final String hadesHabbitId = hadesHabbitQp['id'] ?? hadesHabbitQp['user'] ?? hadesHabbitPath;

      if (hadesHabbitId.isNotEmpty) {
        return Uri.https(
          'm.me',
          '/$hadesHabbitId',
          uri.queryParameters.isEmpty ? null : uri.queryParameters,
        );
      }

      return Uri.https(
        'm.me',
        '/',
        uri.queryParameters.isEmpty ? null : uri.queryParameters,
      );
    }

    if (hadesHabbitScheme == 'sgnl') {
      final Map<String, String> hadesHabbitQp = uri.queryParameters;
      final String? hadesHabbitPhone = hadesHabbitQp['phone'];
      final String? hadesHabbitUsername = hadesHabbitQp['username'];

      if (hadesHabbitPhone != null && hadesHabbitPhone.isNotEmpty) {
        return Uri.https(
          'signal.me',
          '/#p/${hadesHabbitDigitsOnly(hadesHabbitPhone)}',
        );
      }

      if (hadesHabbitUsername != null && hadesHabbitUsername.isNotEmpty) {
        return Uri.https(
          'signal.me',
          '/#u/$hadesHabbitUsername',
        );
      }

      final String hadesHabbitPath = uri.pathSegments.join('/');
      if (hadesHabbitPath.isNotEmpty) {
        return Uri.https(
          'signal.me',
          '/$hadesHabbitPath',
          uri.queryParameters.isEmpty ? null : uri.queryParameters,
        );
      }

      return uri;
    }

    if (hadesHabbitScheme == 'tel') {
      return Uri.parse('tel:${hadesHabbitDigitsOnly(uri.path)}');
    }

    if (hadesHabbitScheme == 'mailto') {
      return uri;
    }

    if (hadesHabbitScheme == 'bnl') {
      final String hadesHabbitNewPath = uri.path.isNotEmpty ? uri.path : '';
      return Uri.https(
        'bnl.com',
        '/$hadesHabbitNewPath',
        uri.queryParameters.isEmpty ? null : uri.queryParameters,
      );
    }

    return uri;
  }

  Future<bool> hadesHabbitOpenWeb(Uri uri) async {
    try {
      if (await launchUrl(
        uri,
        mode: LaunchMode.inAppBrowserView,
      )) {
        return true;
      }

      return await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
    } catch (error) {
      try {
        return await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {
        return false;
      }
    }
  }

  Future<bool> hadesHabbitOpenExternal(Uri uri) async {
    try {
      return await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
    } catch (error) {
      return false;
    }
  }

  void hadesHabbitHandleServerSavedata(String savedata) {

      print('onServerResponse savedata: $savedata');
      if (savedata == 'false') {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute<Widget>(
            builder: (BuildContext context) => const AssetWebViewScreen(
              assetPath: 'assets/hh.html',
            ),
          ),
        );
      }


  }

  Color _hadesHabbitParseHexColor(String hex) {
    String value = hex.trim();
    if (value.startsWith('#')) value = value.substring(1);
    if (value.length == 6) {
      value = 'FF$value';
    }
    final intColor = int.tryParse(value, radix: 16) ?? 0xFF000000;
    return Color(intColor);
  }

  Future<void> _hadesHabbitUpdateAppDataInLocalStorageFromProfile() async {
    final InAppWebViewController? controller = hadesHabbitWebViewController;
    if (controller == null) return;

    final String? token = _hadesHabbitResolveTokenForShip();
    final Map<String, dynamic> map =
    hadesHabbitDeviceProfileInstance.hadesHabbitToMap(fcmToken: token);

    HadesHabbitLoggerService()
        .hadesHabbitLogInfo('updateAppDataFromProfile: ${jsonEncode(map)}');

    await hadesHabbitSaveJsonToLocalStorageAndPrefs(
      controller: controller,
      key: 'app_data',
      data: map,
    );
  }

  void _hadesHabbitUpdateExtraDataFromServerPayload(Map<dynamic, dynamic> root) {
    try {
      final dynamic adataRaw = root['adata'];
      if (adataRaw is Map) {
        final Map adata = adataRaw;

        final dynamic buttonswlRaw = adata['buttonswl'];
        if (buttonswlRaw is List) {
          final List<String> list = buttonswlRaw
              .where((e) => e != null)
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList();
          setState(() {
            _hadesHabbitButtonWhitelist = list;
          });
          HadesHabbitLoggerService()
              .hadesHabbitLogInfo('buttonswl updated: $_hadesHabbitButtonWhitelist');
          _hadesHabbitUpdateBackButtonVisibility();
        }

        if (adata.containsKey('fpscashier')) {
          final dynamic fpsRaw = adata['fpscashier'];
          bool? fpsValue;

          if (fpsRaw is bool) {
            fpsValue = fpsRaw;
          } else if (fpsRaw is num) {
            fpsValue = fpsRaw != 0;
          } else if (fpsRaw is String) {
            final String v = fpsRaw.toLowerCase().trim();
            if (v == 'true' || v == '1' || v == 'yes') fpsValue = true;
            if (v == 'false' || v == '0' || v == 'no') fpsValue = false;
          }

          if (fpsValue != null) {
            final bool old = hadesHabbitDeviceProfileInstance.hadesHabbitSafeCasher;
            hadesHabbitDeviceProfileInstance.hadesHabbitSafeCasher = fpsValue;
            HadesHabbitLoggerService().hadesHabbitLogInfo(
                'fpscashier updated from server payload: $fpsValue');

            _hadesHabbitUpdateAppDataInLocalStorageFromProfile();

            if (!old && fpsValue && hadesHabbitWebViewController != null) {
              HadesHabbitLoggerService().hadesHabbitLogInfo(
                  'fpscashier switched to true, installing JS hooks now');
              _hadesHabbitScheduleSafeInstall(hadesHabbitWebViewController!, label: 'parent');
            }
          }
        }

        final dynamic savelsRaw = adata['savels'];
        if (savelsRaw is Map) {
          hadesHabbitDeviceProfileInstance.hadesHabbitSavels =
          Map<String, dynamic>.from(savelsRaw);
          HadesHabbitLoggerService().hadesHabbitLogInfo(
              'savels stored in profile: ${hadesHabbitDeviceProfileInstance.hadesHabbitSavels}');
          _hadesHabbitUpdateAppDataInLocalStorageFromProfile();
        }
      }
    } catch (e, st) {
      HadesHabbitLoggerService()
          .hadesHabbitLogError('Error in _hadesHabbitUpdateExtraDataFromServerPayload: $e\n$st');
    }
  }

  void _hadesHabbitUpdateSafeAreaFromServerPayload(Map<dynamic, dynamic> root) {
    HadesHabbitLoggerService()
        .hadesHabbitLogInfo('SAFEAREA RAW PAYLOAD: ${jsonEncode(root)}');

    bool? safearea;
    String? bgLightHex;
    String? bgDarkHex;

    final dynamic content = root['content'];
    if (content is Map) {
      if (content['safearea'] != null) {
        final dynamic raw = content['safearea'];
        if (raw is bool) {
          safearea = raw;
        } else if (raw is String) {
          final String v = raw.toLowerCase().trim();
          if (v == 'true' || v == '1' || v == 'yes') safearea = true;
          if (v == 'false' || v == '0' || v == 'no') safearea = false;
        } else if (raw is num) {
          safearea = raw != 0;
        }
      }

      if (content['safearea_color'] != null &&
          content['safearea_color'].toString().trim().isNotEmpty) {
        bgLightHex = content['safearea_color'].toString().trim();
        bgDarkHex = bgLightHex;
      }
    }

    final dynamic adata = root['adata'];
    if (adata is Map) {
      if (safearea == null && adata['safearea'] != null) {
        final dynamic raw = adata['safearea'];
        if (raw is bool) {
          safearea = raw;
        } else if (raw is String) {
          final String v = raw.toLowerCase().trim();
          if (v == 'true' || v == '1' || v == 'yes') safearea = true;
          if (v == 'false' || v == '0' || v == 'no') safearea = false;
        } else if (raw is num) {
          safearea = raw != 0;
        }
      }

      if (adata['bgsareaw'] != null &&
          adata['bgsareaw'].toString().trim().isNotEmpty) {
        bgLightHex = adata['bgsareaw'].toString().trim();
      }
      if (adata['bgsareab'] != null &&
          adata['bgsareab'].toString().trim().isNotEmpty) {
        bgDarkHex = adata['bgsareab'].toString().trim();
      }
    }

    if (safearea == null && root['safearea'] != null) {
      final dynamic raw = root['safearea'];
      if (raw is bool) {
        safearea = raw;
      } else if (raw is String) {
        final String v = raw.toLowerCase().trim();
        if (v == 'true' || v == '1' || v == 'yes') safearea = true;
        if (v == 'false' || v == '0' || v == 'no') safearea = false;
      } else if (raw is num) {
        safearea = raw != 0;
      }
    }

    HadesHabbitLoggerService().hadesHabbitLogInfo(
        'SAFEAREA PARSED: enabled=$safearea, light=$bgLightHex, dark=$bgDarkHex');

    if (safearea == null) {
      return;
    }

    final Brightness platformBrightness =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;

    String? chosenHex;
    if (platformBrightness == Brightness.light) {
      chosenHex = bgLightHex ?? bgDarkHex;
    } else {
      chosenHex = bgDarkHex ?? bgLightHex;
    }

    final bool enabled = safearea;
    Color background =
    enabled ? const Color(0xFF1A1A22) : const Color(0xFF000000);

    if (enabled && chosenHex != null && chosenHex.isNotEmpty) {
      background = _hadesHabbitParseHexColor(chosenHex);
    }

    setState(() {
      _hadesHabbitSafeAreaEnabled = enabled;
      _hadesHabbitSafeAreaBackgroundColor = background;
      hadesHabbitDeviceProfileInstance.hadesHabbitSafeAreaEnabled = enabled;
      hadesHabbitDeviceProfileInstance.hadesHabbitSafeAreaColor =
      enabled ? (chosenHex ?? '#1A1A22') : '';
    });

    () async {
      try {
        final SharedPreferences prefs = await SharedPreferences.getInstance();
        await prefs.setBool('safearea_enabled', enabled);
        await prefs.setString(
          'safearea_color',
          hadesHabbitDeviceProfileInstance.hadesHabbitSafeAreaColor ?? '',
        );
        HadesHabbitLoggerService().hadesHabbitLogInfo(
          'SafeArea saved to prefs: enabled=$enabled, color="${hadesHabbitDeviceProfileInstance.hadesHabbitSafeAreaColor}"',
        );
      } catch (e, st) {
        HadesHabbitLoggerService().hadesHabbitLogError(
            'Error saving SafeArea to prefs: $e\n$st');
      }
    }();

    HadesHabbitLoggerService().hadesHabbitLogInfo(
        'SAFEAREA STATE UPDATED: enabled=$_hadesHabbitSafeAreaEnabled, color=$_hadesHabbitSafeAreaBackgroundColor (brightness=$platformBrightness)');
  }

  bool _hadesHabbitMatchesButtonWhitelist(String url) {
    if (url.isEmpty) return false;
    if (_hadesHabbitButtonWhitelist.isEmpty) return false;
    Uri? uri;
    try {
      uri = Uri.parse(url);
    } catch (_) {
      return false;
    }

    final String host = uri.host.toLowerCase();
    final String full = uri.toString();

    for (final String item in _hadesHabbitButtonWhitelist) {
      final String trimmed = item.trim();
      if (trimmed.isEmpty) continue;

      if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
        if (full.startsWith(trimmed)) return true;
      } else {
        final String domain = trimmed.toLowerCase();
        if (host == domain || host.endsWith('.$domain')) return true;
      }
    }

    return false;
  }

  Future<void> _hadesHabbitUpdateBackButtonVisibility() async {
    final String current = _hadesHabbitCurrentUrl ?? hadesHabbitCurrentUrl;
    final bool shouldShow = _hadesHabbitMatchesButtonWhitelist(current);

    if (_hadesHabbitBackButtonHiddenAfterTap) {
      _hadesHabbitBackButtonHiddenAfterTap = false;
    }

    if (shouldShow != _hadesHabbitShowBackButton) {
      if (mounted) {
        setState(() {
          _hadesHabbitShowBackButton = shouldShow;
        });
      } else {
        _hadesHabbitShowBackButton = shouldShow;
      }
    }
  }

  Future<void> _hadesHabbitHandleBackButtonPressed() async {
    if (mounted) {
      setState(() {
        _hadesHabbitBackButtonHiddenAfterTap = true;
        _hadesHabbitShowBackButton = false;
      });
    } else {
      _hadesHabbitBackButtonHiddenAfterTap = true;
      _hadesHabbitShowBackButton = false;
    }

    if (_hadesHabbitIsPopupVisible) {
      await _hadesHabbitHandlePopupBackPressed();
      return;
    }

    if (hadesHabbitWebViewController == null) return;
    try {
      if (await hadesHabbitWebViewController!.canGoBack()) {
        await hadesHabbitWebViewController!.goBack();
      } else {
        await hadesHabbitWebViewController!.loadUrl(
          urlRequest: URLRequest(url: WebUri(hadesHabbitHomeUrl)),
        );
      }
    } catch (e, st) {
      HadesHabbitLoggerService()
          .hadesHabbitLogError('Error on back button pressed: $e\n$st');
    }
  }

  InAppWebViewSettings _hadesHabbitMainWebViewSettings() {
    return InAppWebViewSettings(
      javaScriptEnabled: true,
      isInspectable: true,
      disableDefaultErrorPage: true,
      mediaPlaybackRequiresUserGesture: false,
      allowsInlineMediaPlayback: true,
      allowsPictureInPictureMediaPlayback: true,
      useOnDownloadStart: true,
      javaScriptCanOpenWindowsAutomatically: true,
      useShouldOverrideUrlLoading: true,
      supportMultipleWindows: true,
      transparentBackground: true,
      thirdPartyCookiesEnabled: true,
      sharedCookiesEnabled: true,
      domStorageEnabled: true,
      databaseEnabled: true,
      cacheEnabled: true,
      mixedContentMode: MixedContentMode.MIXED_CONTENT_ALWAYS_ALLOW,
      allowsBackForwardNavigationGestures: true,
    );
  }

  InAppWebViewSettings _hadesHabbitPopupWebViewSettings() {
    return InAppWebViewSettings(
      javaScriptEnabled: true,
      isInspectable: true,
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

  Future<void> _hadesHabbitSafeEvaluateJavascript(
      InAppWebViewController? controller, {
        required String source,
        String debugName = 'js',
      }) async {
    if (controller == null) return;
    if (!mounted) return;

    try {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      if (!mounted) return;
      await controller.evaluateJavascript(source: source);
    } catch (e) {
      print('WERLOG: safeEvaluateJavascript error [$debugName]: $e');
    }
  }

  Future<void> _hadesHabbitInstallJsErrorLogger(InAppWebViewController controller) async {
    await _hadesHabbitSafeEvaluateJavascript(
      controller,
      debugName: 'installJsErrorLogger',
      source: r'''
        (function() {
          if (window.__ncupJsLoggerInstalled) return;
          window.__ncupJsLoggerInstalled = true;

          function serializeError(err) {
            try {
              if (!err) return null;
              var plain = {};
              Object.getOwnPropertyNames(err).forEach(function(key) {
                plain[key] = err[key];
              });
              return plain;
            } catch (_) {
              return { message: String(err) };
            }
          }

          window.onerror = function(message, source, lineno, colno, error) {
            try {
              var payload = {
                type: 'onerror',
                message: String(message || ''),
                source: String(source || ''),
                lineno: lineno || 0,
                colno: colno || 0,
                error: serializeError(error)
              };
              if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
                window.flutter_inappwebview.callHandler('NcupJSLogger', payload);
              }
            } catch (e) {
              console.log('NcupJSLogger onerror inner fail', e);
            }
          };

          window.addEventListener('unhandledrejection', function(event) {
            try {
              var reason = event.reason;
              var payload = {
                type: 'unhandledrejection',
                reason: serializeError(reason) || { message: String(reason || '') }
              };
              if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
                window.flutter_inappwebview.callHandler('NcupJSLogger', payload);
              }
            } catch (e) {
              console.log('NcupJSLogger unhandledrejection inner fail', e);
            }
          });
        })();
      ''',
    );
  }

  Future<void> _hadesHabbitInstallPostMessageBridge(
      InAppWebViewController controller, {
        required String label,
      }) async {
    await _hadesHabbitSafeEvaluateJavascript(
      controller,
      debugName: 'installPostMessageBridge-$label',
      source: '''
        (function() {
          if (window.__ncupPostMessageBridgeInstalled_$label) return;
          window.__ncupPostMessageBridgeInstalled_$label = true;

          window.addEventListener('message', function(event) {
            try {
              var dataRaw = event.data;
              var dataString;
              try {
                dataString = JSON.stringify(dataRaw);
              } catch (e) {
                dataString = String(dataRaw);
              }

              var hasBridge = !!(window.flutter_inappwebview && window.flutter_inappwebview.callHandler);

              var payload = {
                label: '$label',
                origin: String(event.origin || ''),
                data: dataString,
                href: String(window.location.href || '')
              };

              if (hasBridge) {
                window.flutter_inappwebview.callHandler('NcupPostMessage', payload);
              }

              try {
                var parsed = dataRaw;
                if (typeof parsed === 'string') {
                  parsed = JSON.parse(parsed);
                }
                if (parsed && parsed.type === 'newTab' && parsed.url) {
                  if (hasBridge) {
                    window.flutter_inappwebview.callHandler('NcupCheckoutAction', parsed);
                  }
                }
              } catch (parseErr) {}
            } catch (e) {}
          });
        })();
      ''',
    );
  }

  Future<void> _hadesHabbitInstallCheckoutInterceptor(
      InAppWebViewController controller,
      ) async {
    await _hadesHabbitSafeEvaluateJavascript(
      controller,
      debugName: 'installCheckoutInterceptor',
      source: r'''
        (function() {
          if (window.__ncupCheckoutInterceptorInstalled) return;
          window.__ncupCheckoutInterceptorInstalled = true;

          function sendToFlutter(data) {
            try {
              if (!data || typeof data !== 'object') return;
              if (data.type === 'newTab' && data.url) {
                console.log('[NCUP checkout interceptor] newTab:', data.url);
                if (
                  window.flutter_inappwebview &&
                  window.flutter_inappwebview.callHandler
                ) {
                  window.flutter_inappwebview.callHandler(
                    'NcupCheckoutAction',
                    data
                  );
                }
              }
            } catch (e) {
              console.log('[NCUP checkout interceptor] send error', e);
            }
          }

          function tryParseMaybeJson(value) {
            try {
              if (!value) return null;
              if (typeof value === 'object') {
                return value;
              }
              if (typeof value === 'string') {
                return JSON.parse(value);
              }
              return null;
            } catch (e) {
              return null;
            }
          }

          function tryHandlePayload(payload) {
            try {
              var data = tryParseMaybeJson(payload);
              if (!data) return;

              if (Array.isArray(data)) {
                data.forEach(function(item) {
                  if (item && item.type === 'newTab' && item.url) {
                    sendToFlutter(item);
                  }
                });
                return;
              }

              if (data.type === 'newTab' && data.url) {
                sendToFlutter(data);
                return;
              }

              if (data.savedata) {
                var saved = tryParseMaybeJson(data.savedata);
                if (saved && saved.type === 'newTab' && saved.url) {
                  sendToFlutter(saved);
                  return;
                }
              }

              if (data.data) {
                var nested = tryParseMaybeJson(data.data);
                if (nested && nested.type === 'newTab' && nested.url) {
                  sendToFlutter(nested);
                  return;
                }
              }

              if (data.content) {
                var content = tryParseMaybeJson(data.content);
                if (content && content.type === 'newTab' && content.url) {
                  sendToFlutter(content);
                  return;
                }
              }
            } catch (e) {
              console.log('[NCUP checkout interceptor] handle error', e);
            }
          }

          var originalFetch = window.fetch;
          if (originalFetch) {
            window.fetch = function() {
              return originalFetch.apply(this, arguments).then(function(response) {
                try {
                  var cloned = response.clone();
                  cloned.text().then(function(text) {
                    tryHandlePayload(text);
                  }).catch(function() {});
                } catch (e) {}
                return response;
              });
            };
          }

          var OriginalXHR = window.XMLHttpRequest;
          if (OriginalXHR) {
            window.XMLHttpRequest = function() {
              var xhr = new OriginalXHR();
              var originalOpen = xhr.open;
              var originalSend = xhr.send;

              xhr.open = function() {
                return originalOpen.apply(xhr, arguments);
              };

              xhr.send = function() {
                xhr.addEventListener('load', function() {
                  try {
                    tryHandlePayload(xhr.responseText);
                  } catch (e) {}
                });
                return originalSend.apply(xhr, arguments);
              };

              return xhr;
            };
          }

          var originalOpen = window.open;
          window.open = function(url, target, features) {
            try {
              console.log('[NCUP window.open intercepted]', url, target, features);
            } catch (e) {}

            if (originalOpen) {
              return originalOpen.apply(window, arguments);
            }
            return null;
          };
        })();
      ''',
    );
  }

  Future<void> _hadesHabbitInstallLocalStorageHook(
      InAppWebViewController controller) async {
    await _hadesHabbitSafeEvaluateJavascript(
      controller,
      debugName: 'installLocalStorageHook',
      source: r'''
        (function() {
          if (window.__ncupLocalStorageHookInstalled) return;
          window.__ncupLocalStorageHookInstalled = true;

          try {
            var originalSetItem = window.localStorage.setItem;
            window.localStorage.setItem = function(key, value) {
              try {
                if (window.flutter_inappwebview && window.flutter_inappwebview.callHandler) {
                  window.flutter_inappwebview.callHandler('NcupLocalStorageSetItem', {
                    key: String(key),
                    value: String(value)
                  });
                }
              } catch (e) {
                console.log('Ncup localStorage hook error', e);
              }
              return originalSetItem.apply(this, arguments);
            };
          } catch (e) {
            console.log('Ncup localStorage hook init error', e);
          }
        })();
      ''',
    );
  }

  Future<void> _hadesHabbitSafeInstallAll(
      InAppWebViewController? controller, {
        required String label,
      }) async {
    if (controller == null) return;
    if (!mounted) return;
    if (!hadesHabbitDeviceProfileInstance.hadesHabbitSafeCasher) {
      print('WERLOG: safeInstallAll skipped ($label) because fpscashier=false');
      return;
    }

    try {
      await _hadesHabbitInstallJsErrorLogger(controller);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;
      await _hadesHabbitInstallPostMessageBridge(controller, label: label);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;
      await _hadesHabbitInstallCheckoutInterceptor(controller);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;
      await _hadesHabbitInstallLocalStorageHook(controller);
    } catch (e) {
      print('WERLOG: safeInstallAll error label=$label error=$e');
    }
  }

  void _hadesHabbitScheduleSafeInstall(
      InAppWebViewController controller, {
        required String label,
      }) {
    if (label == 'popup') {
      _hadesHabbitPopupInstallTimer?.cancel();
      _hadesHabbitPopupInstallTimer =
          Timer(const Duration(milliseconds: 450), () async {
            if (!mounted) return;
            await _hadesHabbitSafeInstallAll(controller, label: label);
          });
    } else {
      _hadesHabbitParentInstallTimer?.cancel();
      _hadesHabbitParentInstallTimer =
          Timer(const Duration(milliseconds: 250), () async {
            if (!mounted) return;
            await _hadesHabbitSafeInstallAll(controller, label: label);
          });
    }
  }

  Map<String, dynamic>? _hadesHabbitTryDecodeMap(dynamic value) {
    try {
      if (value == null) return null;
      if (value is Map) {
        return Map<String, dynamic>.from(value);
      }
      if (value is String) {
        final String trimmed = value.trim();
        if (trimmed.isEmpty) return null;
        final dynamic decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          return Map<String, dynamic>.from(decoded);
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _hadesHabbitOpenExternalForJsonNewTab(Uri uri) async {
    if (_hadesHabbitIsAboutBlankUri(uri)) return false;

    final String url = uri.toString();

    if (_hadesHabbitHandledNewTabUrls.contains(url)) {
      print('WERLOG: duplicate JSON newTab ignored url=$url');
      return true;
    }

    _hadesHabbitHandledNewTabUrls.add(url);

    if (_hadesHabbitIsOpeningExternalNewTab) {
      print('WERLOG: external newTab already opening, ignored url=$url');
      return false;
    }

    _hadesHabbitIsOpeningExternalNewTab = true;

    try {
      final bool launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      print('WERLOG: JSON newTab external launched=$launched url=$url');
      return launched;
    } catch (e) {
      print('WERLOG: JSON newTab external error=$e url=$url');
      return false;
    } finally {
      Future<void>.delayed(const Duration(seconds: 2), () {
        _hadesHabbitIsOpeningExternalNewTab = false;
      });
    }
  }

  Future<bool> _hadesHabbitHandleCheckoutAction(dynamic rawPayload) async {
    try {
      Map<String, dynamic>? data = _hadesHabbitTryDecodeMap(rawPayload);
      if (data == null) return false;

      if (data.containsKey('savedata')) {
        final Map<String, dynamic>? savedataMap =
        _hadesHabbitTryDecodeMap(data['savedata']);
        if (savedataMap != null) {
          data = savedataMap;
        }
      }

      if (data.containsKey('data')) {
        final Map<String, dynamic>? dataMap = _hadesHabbitTryDecodeMap(data['data']);
        if (dataMap != null &&
            dataMap['type']?.toString() == 'newTab' &&
            (dataMap['url']?.toString() ?? '').isNotEmpty) {
          data = dataMap;
        }
      }

      if (data.containsKey('content')) {
        final Map<String, dynamic>? contentMap =
        _hadesHabbitTryDecodeMap(data['content']);
        if (contentMap != null &&
            contentMap['type']?.toString() == 'newTab' &&
            (contentMap['url']?.toString() ?? '').isNotEmpty) {
          data = contentMap;
        }
      }

      final String type = data['type']?.toString() ?? '';
      final String url = data['url']?.toString() ?? '';

      if (type == 'newTab' && url.isNotEmpty) {
        final Uri? uri = Uri.tryParse(url);
        if (uri == null || _hadesHabbitIsAboutBlankUri(uri)) {
          print('WERLOG: invalid JSON newTab uri=$url');
          return false;
        }

        if (hadesHabbitIsOneLinkUrl(uri)) {
          HadesHabbitLoggerService().hadesHabbitLogInfo(
              'OneLink newTab detected, loading in WebView: $url');
          hadesHabbitNavigateToUri(url);
          return true;
        }

        print('WERLOG: handle JSON newTab url=$url');
        await _hadesHabbitOpenExternalForJsonNewTab(uri);
        return true;
      }

      return false;
    } catch (e) {
      print('WERLOG: handleCheckoutAction error: $e');
      return false;
    }
  }

  Future<bool> _hadesHabbitOnCreateWindowHandler(
      InAppWebViewController controller,
      CreateWindowAction request,
      ) async {
    final Uri? hadesHabbitUri = request.request.url;
    final String urlString = hadesHabbitUri?.toString() ?? '';

    print(
      'WERLOG: MAIN onCreateWindow '
          'windowId=${request.windowId} '
          'url=$urlString '
          'isDialog=${request.isDialog} '
          'hasGesture=${request.hasGesture}',
    );

    if (hadesHabbitUri != null) {
      _hadesHabbitCurrentUrl = hadesHabbitUri.toString();
      await _hadesHabbitUpdateBackButtonVisibility();

      if (hadesHabbitIsOneLinkUrl(hadesHabbitUri)) {
        HadesHabbitLoggerService().hadesHabbitLogInfo(
            'OneLink onCreateWindow: loading in main WebView: $hadesHabbitUri');
        await controller.loadUrl(
          urlRequest: URLRequest(url: WebUri(hadesHabbitUri.toString())),
        );
        return false;
      }

      if (_hadesHabbitIsGoogleUrl(hadesHabbitUri)) {}

      if (hadesHabbitIsBankScheme(hadesHabbitUri) ||
          ((hadesHabbitUri.scheme == 'http' || hadesHabbitUri.scheme == 'https') &&
              hadesHabbitIsBankDomain(hadesHabbitUri))) {
        await hadesHabbitOpenBank(hadesHabbitUri);
        return false;
      }

      if (hadesHabbitIsBareEmail(hadesHabbitUri)) {
        final Uri hadesHabbitMailto = hadesHabbitToMailto(hadesHabbitUri);
        await hadesHabbitOpenMailExternal(hadesHabbitMailto);
        return false;
      }

      final String hadesHabbitScheme = hadesHabbitUri.scheme.toLowerCase();

      if (hadesHabbitScheme == 'mailto') {
        await hadesHabbitOpenMailExternal(hadesHabbitUri);
        return false;
      }

      if (hadesHabbitScheme == 'tel') {
        await launchUrl(hadesHabbitUri, mode: LaunchMode.externalApplication);
        return false;
      }

      final String host = hadesHabbitUri.host.toLowerCase();
      final bool hadesHabbitIsSocial = host.endsWith('facebook.com') ||
          host.endsWith('instagram.com') ||
          host.endsWith('twitter.com') ||
          host.endsWith('x.com');

      if (hadesHabbitIsSocial) {
        await hadesHabbitOpenExternal(hadesHabbitUri);
        return false;
      }

      if (hadesHabbitIsPlatformLink(hadesHabbitUri)) {
        final Uri hadesHabbitWebUri = hadesHabbitHttpizePlatformUri(hadesHabbitUri);
        await hadesHabbitOpenExternal(hadesHabbitWebUri);
        return false;
      }
    }

    if (!mounted) return false;

    setState(() {
      _hadesHabbitPopupCreateAction = request;
      _hadesHabbitPopupUrl = urlString.isNotEmpty && !_hadesHabbitIsAboutBlankUrl(urlString)
          ? urlString
          : null;
      _hadesHabbitPopupCurrentUrl = _hadesHabbitPopupUrl;
      _hadesHabbitIsPopupVisible = true;
      _hadesHabbitPopupCanGoBack = false;
    });

    return true;
  }

  Future<bool> _hadesHabbitOnPopupCreateWindowHandler(
      InAppWebViewController controller,
      CreateWindowAction createWindowAction,
      ) async {
    final Uri? uri = createWindowAction.request.url;
    final String urlString = uri?.toString() ?? '';

    print(
      'WERLOG: POPUP onCreateWindow '
          'windowId=${createWindowAction.windowId} '
          'url=$urlString',
    );

    if (uri != null && hadesHabbitIsOneLinkUrl(uri)) {
      HadesHabbitLoggerService().hadesHabbitLogInfo(
          'OneLink popup onCreateWindow: loading in popup WebView: $uri');
      await controller.loadUrl(
        urlRequest: URLRequest(url: WebUri(uri.toString())),
      );
      return false;
    }

    if (!mounted) return false;

    if (createWindowAction.windowId != null) {
      setState(() {
        _hadesHabbitPopupCreateAction = createWindowAction;
        _hadesHabbitPopupUrl = urlString.isNotEmpty && !_hadesHabbitIsAboutBlankUrl(urlString)
            ? urlString
            : _hadesHabbitPopupUrl;
        _hadesHabbitPopupCurrentUrl = _hadesHabbitPopupUrl;
        _hadesHabbitIsPopupVisible = true;
      });
      return true;
    }

    if (urlString.isNotEmpty && !_hadesHabbitIsAboutBlankUrl(urlString)) {
      try {
        await controller.loadUrl(
          urlRequest: URLRequest(url: WebUri(urlString)),
        );
      } catch (e) {
        print('WERLOG: popup inner window.open load error: $e url=$urlString');
      }
    }

    return false;
  }

  void _hadesHabbitClosePopup() {
    setState(() {
      _hadesHabbitIsPopupVisible = false;
      _hadesHabbitPopupUrl = null;
      _hadesHabbitPopupCurrentUrl = null;
      _hadesHabbitPopupCreateAction = null;
      _hadesHabbitPopupCanGoBack = false;
      hadesHabbitPopupWebViewController = null;
    });
  }

  Future<void> _hadesHabbitClosePopupAndNotifyParent({
    String reason = 'closed_by_user',
  }) async {
    try {
      await hadesHabbitWebViewController?.evaluateJavascript(
        source: '''
          try {
            window.dispatchEvent(new MessageEvent('message', {
              data: ${jsonEncode({
          'type': 'ncup_popup_closed',
          'reason': reason,
        })},
              origin: window.location.origin
            }));
          } catch(e) {
            console.log('ncup popup close notify failed', e);
          }
        ''',
      );
    } catch (e) {
      print('WERLOG: closePopup notify parent error: $e');
    }
    _hadesHabbitClosePopup();
  }

  Future<void> _hadesHabbitRefreshPopupCanGoBack() async {
    final InAppWebViewController? c = hadesHabbitPopupWebViewController;
    if (c == null) {
      if (_hadesHabbitPopupCanGoBack && mounted) {
        setState(() {
          _hadesHabbitPopupCanGoBack = false;
        });
      }
      return;
    }
    try {
      final bool can = await c.canGoBack();
      if (!mounted) return;
      if (can != _hadesHabbitPopupCanGoBack) {
        setState(() {
          _hadesHabbitPopupCanGoBack = can;
        });
      }
    } catch (e) {
      print('WERLOG: _hadesHabbitRefreshPopupCanGoBack error: $e');
    }
  }

  Future<void> _hadesHabbitHandlePopupBackPressed() async {
    final InAppWebViewController? c = hadesHabbitPopupWebViewController;
    if (c == null) {
      _hadesHabbitClosePopup();
      return;
    }
    try {
      if (await c.canGoBack()) {
        await c.goBack();
        Future<void>.delayed(const Duration(milliseconds: 300), () {
          _hadesHabbitRefreshPopupCanGoBack();
        });
      } else {
        await _hadesHabbitClosePopupAndNotifyParent(reason: 'popup_back_no_history');
      }
    } catch (e) {
      print('WERLOG: _hadesHabbitHandlePopupBackPressed error: $e');
      _hadesHabbitClosePopup();
    }
  }

  bool _hadesHabbitIsCurrentPopupInWhitelist() {
    if (!_hadesHabbitIsPopupVisible) return false;
    final String popupUrlForCheck = _hadesHabbitPopupCurrentUrl ?? _hadesHabbitPopupUrl ?? '';
    return _hadesHabbitMatchesButtonWhitelist(popupUrlForCheck);
  }

  Widget _hadesHabbitBuildPopupWebView() {
    final bool popupInWhitelist = _hadesHabbitIsCurrentPopupInWhitelist();

    final bool showBackArrow = !popupInWhitelist && _hadesHabbitPopupCanGoBack;
    final bool showCloseButton = !popupInWhitelist && !_hadesHabbitPopupCanGoBack;

    return Positioned.fill(
      child: Container(
        color: Colors.black.withOpacity(0.96),
        child: Column(
          children: [
            if (!popupInWhitelist) ...[
              SafeArea(
                bottom: false,
                child: Container(
                  color: Colors.black,
                  child: Row(
                    children: [
                      if (showBackArrow)
                        IconButton(
                          icon: const Icon(Icons.arrow_back,
                              color: Colors.white),
                          onPressed: _hadesHabbitHandlePopupBackPressed,
                        )
                      else if (showCloseButton)
                        IconButton(
                          icon: const Icon(Icons.close, color: Colors.white),
                          onPressed: () {
                            _hadesHabbitClosePopupAndNotifyParent(reason: 'close_button');
                          },
                        ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const Divider(height: 1, color: Colors.white24),
            ],
            Expanded(
              child: InAppWebView(
                windowId: _hadesHabbitPopupCreateAction?.windowId,
                initialUrlRequest:
                (_hadesHabbitPopupCreateAction?.windowId == null) && _hadesHabbitPopupUrl != null
                    ? URLRequest(url: WebUri(_hadesHabbitPopupUrl!))
                    : null,
                initialSettings: _hadesHabbitPopupWebViewSettings(),
                onWebViewCreated:
                    (InAppWebViewController popupController) async {
                  hadesHabbitPopupWebViewController = popupController;

                  print(
                    'WERLOG: popup created '
                        'windowId=${_hadesHabbitPopupCreateAction?.windowId} '
                        'initialUrl=${_hadesHabbitPopupUrl ?? _hadesHabbitPopupCreateAction?.request.url}',
                  );

                  final String popupInitUrl =
                      _hadesHabbitPopupUrl ?? _hadesHabbitPopupCreateAction?.request.url?.toString() ?? '';
                  if (popupInitUrl.isNotEmpty) {
                    final Uri? popupUri = Uri.tryParse(popupInitUrl);
                    if (popupUri != null && _hadesHabbitIsGoogleUrl(popupUri)) {
                      await _hadesHabbitApplyGoogleUserAgentForPopup();
                    }
                  }

                  popupController.addJavaScriptHandler(
                    handlerName: 'NcupLocalStorageSetItem',
                    callback: (List<dynamic> args) async {
                      try {
                        if (args.isEmpty) return null;
                        final dynamic raw = args.first;
                        if (raw is Map) {
                          final String key = raw['key']?.toString() ?? '';
                          final String value = raw['value']?.toString() ?? '';
                          if (key.isNotEmpty) {
                            final SharedPreferences prefs =
                            await SharedPreferences.getInstance();
                            await prefs.setString(key, value);
                            HadesHabbitLoggerService().hadesHabbitLogInfo(
                                'NcupLocalStorageSetItem (popup): saved key="$key" len=${value.length}');
                          }
                        }
                      } catch (e, st) {
                        HadesHabbitLoggerService().hadesHabbitLogError(
                            'NcupLocalStorageSetItem popup handler error: $e\n$st');
                      }
                      return null;
                    },
                  );

                  popupController.addJavaScriptHandler(
                    handlerName: 'NcupCheckoutAction',
                    callback: (List<dynamic> args) async {
                      print('WERLOG: POPUP NcupCheckoutAction args=$args');
                      if (args.isNotEmpty) {
                        await _hadesHabbitHandleCheckoutAction(args.first);
                      }
                      return null;
                    },
                  );

                  popupController.addJavaScriptHandler(
                    handlerName: 'NcupPostMessage',
                    callback: (List<dynamic> args) async {
                      try {
                        if (args.isEmpty) return null;
                        final dynamic first = args.first;
                        final dynamic dataToHandle = (first is Map && first['data'] != null)
                            ? first['data']
                            : first;
                        await _hadesHabbitHandleCheckoutAction(dataToHandle);
                      } catch (e) {
                        print('WERLOG: POPUP NcupPostMessage handler error: $e');
                      }
                      return null;
                    },
                  );

                  popupController.addJavaScriptHandler(
                    handlerName: 'NcupJSLogger',
                    callback: (List<dynamic> args) {
                      print('WERLOG: POPUP JS error payload: $args');
                      return null;
                    },
                  );
                },
                onPermissionRequest: (controller, request) async {
                  return PermissionResponse(
                    resources: request.resources,
                    action: PermissionResponseAction.GRANT,
                  );
                },
                onLoadStart: (controller, uri) async {
                  print('WERLOG: popup onLoadStart url=$uri');
                  if (uri != null && !_hadesHabbitIsAboutBlankUri(uri)) {
                    if (_hadesHabbitIsGoogleUrl(uri)) {
                      await _hadesHabbitApplyGoogleUserAgentForPopup();
                    }

                    if (mounted) {
                      setState(() {
                        _hadesHabbitPopupCurrentUrl = uri.toString();
                        if (_hadesHabbitBackButtonHiddenAfterTap) {
                          _hadesHabbitBackButtonHiddenAfterTap = false;
                        }
                      });
                    }
                  }
                  _hadesHabbitRefreshPopupCanGoBack();
                },
                onLoadStop: (controller, uri) async {
                  print('WERLOG: popup onLoadStop url=$uri');
                  if (uri != null && !_hadesHabbitIsAboutBlankUri(uri)) {
                    if (mounted) {
                      setState(() {
                        _hadesHabbitPopupCurrentUrl = uri.toString();
                      });
                    }
                  }
                  if (!_hadesHabbitIsAboutBlankUri(uri)) {
                    _hadesHabbitScheduleSafeInstall(controller, label: 'popup');
                  }
                  _hadesHabbitRefreshPopupCanGoBack();
                },
                onUpdateVisitedHistory: (controller, url, isReload) async {
                  if (url != null && !_hadesHabbitIsAboutBlankUri(url)) {
                    if (mounted) {
                      setState(() {
                        _hadesHabbitPopupCurrentUrl = url.toString();
                        if (_hadesHabbitBackButtonHiddenAfterTap) {
                          _hadesHabbitBackButtonHiddenAfterTap = false;
                        }
                      });
                    }
                  }
                  _hadesHabbitRefreshPopupCanGoBack();
                },
                onCreateWindow: _hadesHabbitOnPopupCreateWindowHandler,
                shouldOverrideUrlLoading: (
                    InAppWebViewController controller,
                    NavigationAction navigationAction,
                    ) async {
                  final Uri? uri = navigationAction.request.url;
                  if (uri == null) {
                    return NavigationActionPolicy.ALLOW;
                  }

                  if (_hadesHabbitIsAboutBlankUri(uri)) {
                    return NavigationActionPolicy.ALLOW;
                  }

                  if (hadesHabbitIsOneLinkUrl(uri)) {
                    HadesHabbitLoggerService().hadesHabbitLogInfo(
                        'OneLink popup shouldOverride: ALLOW in popup: $uri');
                    return NavigationActionPolicy.ALLOW;
                  }

                  if (_hadesHabbitIsGoogleUrl(uri)) {
                    await _hadesHabbitApplyGoogleUserAgentForPopup();
                    return NavigationActionPolicy.ALLOW;
                  }

                  final String scheme = uri.scheme.toLowerCase();

                  if (hadesHabbitIsBareEmail(uri)) {
                    final Uri mailto = hadesHabbitToMailto(uri);
                    await hadesHabbitOpenMailExternal(mailto);
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (scheme == 'mailto') {
                    await hadesHabbitOpenMailExternal(uri);
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (scheme == 'tel') {
                    await launchUrl(uri,
                        mode: LaunchMode.externalApplication);
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (hadesHabbitIsBankScheme(uri) ||
                      ((scheme == 'http' || scheme == 'https') &&
                          hadesHabbitIsBankDomain(uri))) {
                    await hadesHabbitOpenBank(uri);
                    return NavigationActionPolicy.CANCEL;
                  }

                  if (scheme != 'http' && scheme != 'https') {
                    print(
                      'WERLOG: popup non-http/https scheme=$scheme url=$uri, trying external app',
                    );
                    await hadesHabbitTryOpenUnknownSchemeExternally(uri);
                    return NavigationActionPolicy.CANCEL;
                  }

                  return NavigationActionPolicy.ALLOW;
                },
                onCloseWindow: (controller) {
                  print('WERLOG: popup onCloseWindow');
                  _hadesHabbitClosePopup();
                },
                onLoadError: (controller, uri, code, message) async {
                  print(
                    'WERLOG: popup onLoadError url=$uri code=$code msg=$message',
                  );
                },
                onReceivedError: (controller, request, error) async {
                  print(
                    'WERLOG: popup onReceivedError '
                        'url=${request.url} '
                        'type=${error.type} '
                        'desc=${error.description}',
                  );
                },
                onReceivedHttpError:
                    (controller, request, errorResponse) async {
                  print(
                    'WERLOG: popup onReceivedHttpError '
                        'url=${request.url} '
                        'status=${errorResponse.statusCode} '
                        'reason=${errorResponse.reasonPhrase}',
                  );
                },
                onConsoleMessage: (controller, consoleMessage) {
                  print(
                    'WERLOG: popup console: '
                        '${consoleMessage.messageLevel} ${consoleMessage.message}',
                  );
                },
                onDownloadStartRequest: (controller, req) async {
                  print(
                      'WERLOG: popup download for url=${req.url}, opening external');
                  await hadesHabbitOpenExternal(req.url);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    hadesHabbitBindNotificationTap();

    final Color bgColor =
    _hadesHabbitSafeAreaEnabled ? _hadesHabbitSafeAreaBackgroundColor : Colors.black;

    final Widget webView = Stack(
      children: <Widget>[
        if (hadesHabbitCoverVisible)
          const Center(child: LoadingScreen())
        else
          Container(
            color: bgColor,
            child: Stack(
              children: <Widget>[
                InAppWebView(
                  key: ValueKey<int>(hadesHabbitWebViewKeyCounter),
                  initialSettings: _hadesHabbitMainWebViewSettings(),
                  initialUrlRequest: URLRequest(
                    url: WebUri(hadesHabbitHomeUrl),
                  ),
                  onWebViewCreated:
                      (InAppWebViewController controller) async {
                    hadesHabbitWebViewController = controller;
                    _hadesHabbitCurrentUrl = hadesHabbitHomeUrl;

                    hadesHabbitBosunInstance ??= HadesHabbitBosunViewModel(
                      hadesHabbitDeviceProfileInstance: hadesHabbitDeviceProfileInstance,
                      hadesHabbitAnalyticsSpyInstance: hadesHabbitAnalyticsSpyInstance,
                    );

                    hadesHabbitCourier ??= HadesHabbitCourierService(
                      hadesHabbitBosun: hadesHabbitBosunInstance!,
                      hadesHabbitGetWebViewController: () => hadesHabbitWebViewController,
                    );

                    try {
                      final ua = await controller.evaluateJavascript(
                        source: "navigator.userAgent",
                      );
                      if (ua is String && ua.trim().isNotEmpty) {
                        _hadesHabbitBaseUserAgent = ua.trim();
                        _hadesHabbitCurrentUserAgent = _hadesHabbitBaseUserAgent!;
                        hadesHabbitDeviceProfileInstance.hadesHabbitBaseUserAgent =
                            _hadesHabbitBaseUserAgent;
                        HadesHabbitLoggerService().hadesHabbitLogInfo(
                            'Initial WebView User-Agent: $_hadesHabbitBaseUserAgent');
                        print(
                            '[UA] INITIAL WEBVIEW USER AGENT: $_hadesHabbitBaseUserAgent');
                      }
                    } catch (e) {
                      HadesHabbitLoggerService().hadesHabbitLogWarn(
                          'Failed to read navigator.userAgent on create: $e');
                    }

                    await _hadesHabbitApplyNormalUserAgentIfNeeded();

                    controller.addJavaScriptHandler(
                      handlerName: 'NcupLocalStorageSetItem',
                      callback: (List<dynamic> args) async {
                        try {
                          if (args.isEmpty) return null;
                          final dynamic raw = args.first;
                          if (raw is Map) {
                            final String key =
                                raw['key']?.toString() ?? '';
                            final String value =
                                raw['value']?.toString() ?? '';
                            if (key.isNotEmpty) {
                              final SharedPreferences prefs =
                              await SharedPreferences.getInstance();
                              await prefs.setString(key, value);
                              HadesHabbitLoggerService().hadesHabbitLogInfo(
                                  'NcupLocalStorageSetItem (main): saved key="$key" len=${value.length}');
                            }
                          }
                        } catch (e, st) {
                          HadesHabbitLoggerService().hadesHabbitLogError(
                              'NcupLocalStorageSetItem main handler error: $e\n$st');
                        }
                        return null;
                      },
                    );

                    controller.addJavaScriptHandler(
                      handlerName: 'onServerResponse',
                      callback: (List<dynamic> args) async {
                        if (args.isEmpty) return null;

                        print("Get Data server $args");

                        try {
                          dynamic first = args[0];

                          if (first is List && first.isNotEmpty) {
                            first = first.first;
                          }

                          final bool handled =
                          await _hadesHabbitHandleCheckoutAction(first);
                          if (handled) {}

                          if (first is Map) {
                            final Map<dynamic, dynamic> root = first;

                            if (root['savedata'] != null) {
                              hadesHabbitHandleServerSavedata(
                                  root['savedata'].toString());
                              await _hadesHabbitHandleCheckoutAction(root['savedata']);
                            }

                            _hadesHabbitUpdateExtraDataFromServerPayload(root);
                            _hadesHabbitUpdateSafeAreaFromServerPayload(root);
                            await _hadesHabbitUpdateUserAgentFromServerPayload(root);

                            await _hadesHabbitApplyNormalUserAgentIfNeeded();

                            try {
                              if (!_hadesHabbitLoadedJsExecutedOnce) {
                                final dynamic adataRaw = root['adata'];
                                if (adataRaw is Map) {
                                  final Map adata = adataRaw;
                                  final dynamic loadedJsRaw =
                                  adata['loadedjs'];
                                  if (loadedJsRaw != null) {
                                    final String loadedJs =
                                    loadedJsRaw.toString().trim();
                                    if (loadedJs.isNotEmpty) {
                                      _hadesHabbitPendingLoadedJs = loadedJs;
                                      HadesHabbitLoggerService().hadesHabbitLogInfo(
                                        'loadedjs received, will execute ONCE after 6 seconds',
                                      );

                                      Future<void>.delayed(
                                        const Duration(seconds: 6),
                                            () async {
                                          if (!mounted) return;
                                          if (_hadesHabbitLoadedJsExecutedOnce) {
                                            HadesHabbitLoggerService()
                                                .hadesHabbitLogInfo(
                                                'Skipping loadedjs: already executed once');
                                            return;
                                          }
                                          if (hadesHabbitWebViewController ==
                                              null) {
                                            HadesHabbitLoggerService()
                                                .hadesHabbitLogWarn(
                                                'Skipping loadedjs execution: controller is null');
                                            return;
                                          }
                                          final String? jsToRun =
                                              _hadesHabbitPendingLoadedJs;
                                          if (jsToRun == null ||
                                              jsToRun.isEmpty) {
                                            return;
                                          }
                                          HadesHabbitLoggerService().hadesHabbitLogInfo(
                                              'Executing loadedjs from server payload (ONCE, delayed 6s)');
                                          try {
                                            await hadesHabbitWebViewController
                                                ?.evaluateJavascript(
                                              source: jsToRun,
                                            );
                                            _hadesHabbitLoadedJsExecutedOnce = true;
                                          } catch (e, st) {
                                            HadesHabbitLoggerService().hadesHabbitLogError(
                                                'Error executing delayed loadedjs: $e\n$st');
                                          }
                                        },
                                      );
                                    }
                                  }
                                }
                              } else {
                                HadesHabbitLoggerService().hadesHabbitLogInfo(
                                    'loadedjs ignored: already executed once earlier');
                              }
                            } catch (e, st) {
                              HadesHabbitLoggerService().hadesHabbitLogError(
                                  'Error scheduling loadedjs: $e\n$st');
                            }
                          }
                        } catch (e, st) {
                          print('onServerResponse error: $e\n$st');
                        }

                        return null;
                      },
                    );

                    controller.addJavaScriptHandler(
                      handlerName: 'NcupCheckoutAction',
                      callback: (List<dynamic> args) async {
                        try {
                          print('WERLOG: MAIN NcupCheckoutAction args=$args');
                          if (args.isNotEmpty) {
                            await _hadesHabbitHandleCheckoutAction(args.first);
                          }
                        } catch (e) {
                          print(
                              'WERLOG: MAIN NcupCheckoutAction error: $e');
                        }
                        return null;
                      },
                    );

                    controller.addJavaScriptHandler(
                      handlerName: 'NcupJSLogger',
                      callback: (List<dynamic> args) {
                        try {
                          final dynamic payload =
                          args.isNotEmpty ? args.first : null;
                          print('WERLOG: MAIN JS error payload: $payload');
                        } catch (e) {
                          print('WERLOG: NcupJSLogger handler error: $e');
                        }
                        return null;
                      },
                    );

                    controller.addJavaScriptHandler(
                      handlerName: 'NcupPostMessage',
                      callback: (List<dynamic> args) async {
                        try {
                          if (args.isEmpty) return null;
                          final dynamic first = args.first;
                          final dynamic dataToHandle = (first is Map && first['data'] != null)
                              ? first['data']
                              : first;
                          await _hadesHabbitHandleCheckoutAction(dataToHandle);
                        } catch (e) {
                          print('WERLOG: MAIN NcupPostMessage handler error: $e');
                        }
                        return null;
                      },
                    );
                  },
                  onPermissionRequest: (controller, request) async {
                    return PermissionResponse(
                      resources: request.resources,
                      action: PermissionResponseAction.GRANT,
                    );
                  },
                  onLoadStart:
                      (InAppWebViewController controller, Uri? uri) async {
                    setState(() {
                      hadesHabbitStartLoadTimestamp =
                          DateTime.now().millisecondsSinceEpoch;
                    });

                    final Uri? hadesHabbitViewUri = uri;
                    if (hadesHabbitViewUri != null) {
                      _hadesHabbitCurrentUrl = hadesHabbitViewUri.toString();

                      await _hadesHabbitSwitchUserAgentForUrl(hadesHabbitViewUri);

                      await _hadesHabbitUpdateBackButtonVisibility();

                      if (hadesHabbitIsBareEmail(hadesHabbitViewUri)) {
                        try {
                          await controller.stopLoading();
                        } catch (_) {}
                        final Uri hadesHabbitMailto = hadesHabbitToMailto(hadesHabbitViewUri);
                        await hadesHabbitOpenMailExternal(hadesHabbitMailto);
                        return;
                      }

                      final String hadesHabbitScheme =
                      hadesHabbitViewUri.scheme.toLowerCase();

                      if (hadesHabbitScheme == 'mailto') {
                        try {
                          await controller.stopLoading();
                        } catch (_) {}
                        await hadesHabbitOpenMailExternal(hadesHabbitViewUri);
                        return;
                      }

                      if (hadesHabbitIsBankScheme(hadesHabbitViewUri)) {
                        try {
                          await controller.stopLoading();
                        } catch (_) {}
                        await hadesHabbitOpenBank(hadesHabbitViewUri);
                        return;
                      }

                      if (hadesHabbitScheme != 'http' && hadesHabbitScheme != 'https') {
                        try {
                          await controller.stopLoading();
                        } catch (_) {}
                        await hadesHabbitTryOpenUnknownSchemeExternally(hadesHabbitViewUri);
                      }
                    }
                  },
                  onLoadError: (
                      InAppWebViewController controller,
                      Uri? uri,
                      int code,
                      String message,
                      ) async {
                    if (hadesHabbitIsCancelledLoadError(description: message)) {
                      print('WERLOG: ignoring cancelled load (code=$code, url=$uri)');
                      return;
                    }

                    final int hadesHabbitNow =
                        DateTime.now().millisecondsSinceEpoch;
                    final String hadesHabbitEvent =
                        'InAppWebViewError(code=$code, message=$message)';

                    await hadesHabbitPostStat(
                      event: hadesHabbitEvent,
                      timeStart: hadesHabbitNow,
                      timeFinish: hadesHabbitNow,
                      url: uri?.toString() ?? '',
                      appSid: hadesHabbitAnalyticsSpyInstance.hadesHabbitAppsFlyerUid,
                      firstPageLoadTs: hadesHabbitFirstPageTimestamp,
                    );
                  },
                  onReceivedError: (
                      InAppWebViewController controller,
                      WebResourceRequest request,
                      WebResourceError error,
                      ) async {
                    final String hadesHabbitDescription =
                    (error.description ?? '').toString();

                    if (hadesHabbitIsCancelledLoadError(
                        description: hadesHabbitDescription, type: error.type)) {
                      print(
                          'WERLOG: ignoring cancelled load (type=${error.type}, url=${request.url})');
                      return;
                    }

                    final int hadesHabbitNow =
                        DateTime.now().millisecondsSinceEpoch;
                    final String hadesHabbitEvent =
                        'WebResourceError(code=$error, message=$hadesHabbitDescription)';

                    await hadesHabbitPostStat(
                      event: hadesHabbitEvent,
                      timeStart: hadesHabbitNow,
                      timeFinish: hadesHabbitNow,
                      url: request.url?.toString() ?? '',
                      appSid: hadesHabbitAnalyticsSpyInstance.hadesHabbitAppsFlyerUid,
                      firstPageLoadTs: hadesHabbitFirstPageTimestamp,
                    );
                  },
                  onLoadStop:
                      (InAppWebViewController controller, Uri? uri) async {
                    setState(() {
                      hadesHabbitCurrentUrl = uri.toString();
                      _hadesHabbitCurrentUrl = hadesHabbitCurrentUrl;
                    });

                    if (uri != null) {
                      await _hadesHabbitSwitchUserAgentForUrl(uri);
                    }

                    if (!_hadesHabbitIsAboutBlankUri(uri)) {
                      _hadesHabbitScheduleSafeInstall(controller, label: 'parent');
                    }

                    await hadesHabbitDebugPrintCurrentUserAgent();

                    await _hadesHabbitSendAllDataToPageTwice();
                    await _hadesHabbitUpdateBackButtonVisibility();

                    Future<void>.delayed(
                      const Duration(seconds: 20),
                          () {
                        hadesHabbitSendLoadedOnce(
                          url: hadesHabbitCurrentUrl.toString(),
                          timestart: hadesHabbitStartLoadTimestamp,
                        );
                      },
                    );
                  },
                  onUpdateVisitedHistory:
                      (controller, url, isReload) async {
                    if (url != null && !_hadesHabbitIsAboutBlankUri(url)) {
                      _hadesHabbitCurrentUrl = url.toString();
                      await _hadesHabbitUpdateBackButtonVisibility();
                      await _hadesHabbitSwitchUserAgentForUrl(url);
                    }
                  },
                  shouldOverrideUrlLoading:
                      (InAppWebViewController controller,
                      NavigationAction action) async {
                    final Uri? hadesHabbitUri = action.request.url;
                    if (hadesHabbitUri == null) {
                      return NavigationActionPolicy.ALLOW;
                    }

                    _hadesHabbitCurrentUrl = hadesHabbitUri.toString();
                    await _hadesHabbitUpdateBackButtonVisibility();

                    if (_hadesHabbitIsAboutBlankUri(hadesHabbitUri)) {
                      return NavigationActionPolicy.ALLOW;
                    }

                    if (hadesHabbitIsOneLinkUrl(hadesHabbitUri)) {
                      HadesHabbitLoggerService().hadesHabbitLogInfo(
                          'OneLink shouldOverride: ALLOW in WebView: $hadesHabbitUri');
                      return NavigationActionPolicy.ALLOW;
                    }

                    if (_hadesHabbitIsGoogleUrl(hadesHabbitUri)) {
                      _hadesHabbitIsCurrentlyOnGoogle = true;
                      await _hadesHabbitApplyGoogleUserAgent();
                      return NavigationActionPolicy.ALLOW;
                    } else {
                      if (_hadesHabbitIsCurrentlyOnGoogle) {
                        _hadesHabbitIsCurrentlyOnGoogle = false;
                      }
                      await _hadesHabbitApplyNormalUserAgentIfNeeded();
                    }

                    if (hadesHabbitIsBareEmail(hadesHabbitUri)) {
                      final Uri hadesHabbitMailto = hadesHabbitToMailto(hadesHabbitUri);
                      await hadesHabbitOpenMailExternal(hadesHabbitMailto);
                      return NavigationActionPolicy.CANCEL;
                    }

                    final String hadesHabbitScheme = hadesHabbitUri.scheme.toLowerCase();

                    if (hadesHabbitScheme == 'mailto') {
                      await hadesHabbitOpenMailExternal(hadesHabbitUri);
                      return NavigationActionPolicy.CANCEL;
                    }

                    if (hadesHabbitIsBankScheme(hadesHabbitUri)) {
                      await hadesHabbitOpenBank(hadesHabbitUri);
                      return NavigationActionPolicy.CANCEL;
                    }

                    if ((hadesHabbitScheme == 'http' || hadesHabbitScheme == 'https') &&
                        hadesHabbitIsBankDomain(hadesHabbitUri)) {
                      await hadesHabbitOpenBank(hadesHabbitUri);

                      if (_hadesHabbitIsAdobeRedirect(hadesHabbitUri)) {
                        if (context.mounted) {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) =>
                                  HadesHabbitAdobeRedirectScreen(uri: hadesHabbitUri),
                            ),
                          );
                        }
                        return NavigationActionPolicy.CANCEL;
                      }
                      return NavigationActionPolicy.CANCEL;
                    }

                    if (hadesHabbitScheme == 'tel') {
                      await launchUrl(
                        hadesHabbitUri,
                        mode: LaunchMode.externalApplication,
                      );
                      return NavigationActionPolicy.CANCEL;
                    }

                    final String host = hadesHabbitUri.host.toLowerCase();
                    final bool hadesHabbitIsSocial =
                        host.endsWith('facebook.com') ||
                            host.endsWith('instagram.com') ||
                            host.endsWith('twitter.com') ||
                            host.endsWith('x.com');

                    if (hadesHabbitIsSocial) {
                      await hadesHabbitOpenExternal(hadesHabbitUri);
                      return NavigationActionPolicy.CANCEL;
                    }

                    if (hadesHabbitIsPlatformLink(hadesHabbitUri)) {
                      final Uri hadesHabbitWebUri =
                      hadesHabbitHttpizePlatformUri(hadesHabbitUri);
                      await hadesHabbitOpenExternal(hadesHabbitWebUri);
                      return NavigationActionPolicy.CANCEL;
                    }

                    if (hadesHabbitScheme != 'http' && hadesHabbitScheme != 'https') {
                      await hadesHabbitTryOpenUnknownSchemeExternally(hadesHabbitUri);
                      return NavigationActionPolicy.CANCEL;
                    }

                    return NavigationActionPolicy.ALLOW;
                  },
                  onCreateWindow: _hadesHabbitOnCreateWindowHandler,
                  onCloseWindow: (controller) {
                    print('WERLOG: MAIN onCloseWindow');
                  },
                  onDownloadStartRequest: (
                      InAppWebViewController controller,
                      DownloadStartRequest req,
                      ) async {
                    await hadesHabbitOpenExternal(req.url);
                  },
                  onConsoleMessage: (controller, consoleMessage) {
                    print(
                      'WERLOG: MAIN console: '
                          '${consoleMessage.messageLevel} ${consoleMessage.message}',
                    );
                  },
                ),
                Visibility(
                  visible: !hadesHabbitVeilVisible,
                  child: const Center(child: LoadingScreen()),
                ),
                if (_hadesHabbitIsPopupVisible &&
                    (_hadesHabbitPopupUrl != null || _hadesHabbitPopupCreateAction != null))
                  _hadesHabbitBuildPopupWebView(),
              ],
            ),
          ),
      ],
    );

    final bool popupInWhitelist = _hadesHabbitIsCurrentPopupInWhitelist();

    final bool whitelistMatch =
        (!_hadesHabbitIsPopupVisible && _hadesHabbitShowBackButton) || popupInWhitelist;

    final bool shouldShowTopBackBar =
        whitelistMatch && !_hadesHabbitBackButtonHiddenAfterTap;

    final Color topBarColor =
    _hadesHabbitSafeAreaEnabled ? _hadesHabbitSafeAreaBackgroundColor : Colors.black;

    final Widget topBackBar = shouldShowTopBackBar
        ? Container(
      color: topBarColor,
      padding: const EdgeInsets.only(left: 4, right: 4),
      height: 48,
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: _hadesHabbitHandleBackButtonPressed,
          ),
        ],
      ),
    )
        : const SizedBox.shrink();

    final Widget fullScreen = Column(
      children: [
        topBackBar,
        Expanded(child: webView),
      ],
    );

    final Widget body = _hadesHabbitSafeAreaEnabled
        ? SafeArea(
      child: fullScreen,
    )
        : fullScreen;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: bgColor,
        body: SizedBox.expand(
          child: ColoredBox(
            color: bgColor,
            child: body,
          ),
        ),
      ),
    );
  }

  bool _hadesHabbitIsAdobeRedirect(Uri uri) {
    final String host = uri.host.toLowerCase();
    return host == 'c00.adobe.com';
  }
}

// ---------------------- Экран для c00.adobe.com ----------------------

class HadesHabbitAdobeRedirectScreen extends StatelessWidget {
  final Uri uri;

  const HadesHabbitAdobeRedirectScreen({super.key, required this.uri});

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: Color(0xFF111111),
      body: Padding(
        padding: EdgeInsets.all(20),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                "Go to the App Store and download the app.",
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                ),
              ),
              SizedBox(height: 24),
              SizedBox(height: 40),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// main()
// ============================================================================

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Firebase.initializeApp();
  FirebaseMessaging.onBackgroundMessage(hadesHabbitFcmBackgroundHandler);

  if (Platform.isAndroid) {
    await InAppWebViewController.setWebContentsDebuggingEnabled(true);
  }

  tz_data.initializeTimeZones();

  runApp(
    const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: HadesHabbitHall(),
    ),
  );
}