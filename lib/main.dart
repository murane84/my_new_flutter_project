import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart'
    show kIsWeb, kReleaseMode, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
// (Newer Flutter keeps the iOS page transition in the cupertino library.)
import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter_native_splash/flutter_native_splash.dart';
import 'widgets/splash_particles.dart';
import 'widgets/busy_overlay.dart';
import 'services/app_busy.dart';
import 'services/perf_mode.dart';
import 'services/prefs_guard.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:provider/provider.dart';
// Prefixed: package:provider also exports Consumer/ChangeNotifierProvider.
import 'package:flutter_riverpod/flutter_riverpod.dart' as rp;
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'services/share_inbox.dart';
import 'services/windows_intake.dart';
import 'services/wallet_lock.dart';
import 'utils/brand_theme.dart';
import 'screens/theme_provider.dart';
import 'screens/api_service.dart';
import 'screens/home_page.dart';
import 'screens/preload_screen.dart';
import 'screens/login_screen.dart';
import 'screens/register_screen.dart';
import 'screens/auth_page.dart';
import 'screens/lock_screen.dart';
import 'services/biometric_service.dart';
import 'screens/chat_page.dart';
import 'screens/music_controls.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'services/audio_handler.dart';
import 'services/notif_service.dart';
import 'services/call_lock.dart';
import 'services/contact_names.dart';
import 'services/fcm_service.dart';
import 'services/metadata_overrides.dart';
import 'services/live_session_service.dart' show liveHostNotify;
import 'utils/toast_helper.dart';
import 'utils/session_events.dart';
import 'services/plan_limits.dart';
import 'services/text_style_pref.dart';
import 'utils/prefs_now.dart';
import 'utils/popup_shell.dart' show GlobalTapOrigin;
import 'screens/token_helper.dart' show warmMediaAuth;
import 'state/playback_state.dart' show providerContainer;
import 'services/web_update_checker.dart';
import 'utils/readable.dart';
import 'utils/chat_background.dart' show loadChatBackground;
import 'services/haptics.dart';
import 'utils/motion.dart';
import 'utils/radii.dart';
import 'utils/emoji_field.dart' show startPointerTracking;
import 'utils/depth.dart';
import 'widgets/ozily_wordmark.dart';
import 'widgets/day_look.dart';
import 'services/personal_days.dart';
import 'services/group_meta.dart';
import 'services/opening_chime.dart';
import 'services/splash_style.dart';
import 'services/special_day.dart';
import 'services/emoji_font.dart';
import 'services/error_log.dart';
import 'services/wallet_vault.dart';

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
bool _spaceFullHooked = false;
final GlobalKey<ScaffoldMessengerState> scaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

// ── Share-into-Aluta (receive images shared from other apps) ─────────────────
// Android/iOS only. The plugin has no web/Windows implementation, so guard every
// call — invoking it there would throw MissingPluginException.
bool get _shareIntakeSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// Listen for images shared in while the app is already running.
void _listenForSharedMedia() {
  if (!_shareIntakeSupported) return;
  try {
    ReceiveSharingIntent.instance.getMediaStream().listen((files) {
      // An SMS shared from the Messages app arrives as text.
      for (final f in files) {
        if (f.type == SharedMediaType.text && f.path.trim().isNotEmpty) {
          ShareInbox.instance.addText(f.path);
          navigatorKey.currentState?.popUntil((r) => r.isFirst);
        }
      }
      final media = files
          .where((f) =>
              f.type == SharedMediaType.image ||
              f.type == SharedMediaType.video ||
              f.type == SharedMediaType.file)
          .map((f) => f.path)
          .toList();
      if (media.isEmpty) return;
      ShareInbox.instance.add(media);
      // Surface the friend list (with its "tap a contact to send" banner) in
      // case the share arrived while the user was in a chat or sub-screen.
      navigatorKey.currentState?.popUntil((r) => r.isFirst);
      ReceiveSharingIntent.instance.reset();
    }, onError: (_) {});
  } catch (_) {/* platform without the plugin */}
}

/// Consume any image the app was COLD-LAUNCHED with (shared while it was closed)
/// and stash it for the recipient picker to present once we're signed in.
Future<void> consumeInitialSharedMedia() async {
  if (!_shareIntakeSupported) return;
  try {
    final files = await ReceiveSharingIntent.instance.getInitialMedia();
    for (final f in files) {
      if (f.type == SharedMediaType.text && f.path.trim().isNotEmpty) {
        ShareInbox.instance.addText(f.path);
      }
    }
    final media = files
        .where((f) =>
            f.type == SharedMediaType.image ||
            f.type == SharedMediaType.video ||
            f.type == SharedMediaType.file)
        .map((f) => f.path)
        .toList();
    if (media.isNotEmpty) {
      ShareInbox.instance.add(media);
      ReceiveSharingIntent.instance.reset();
    }
  } catch (_) {/* platform without the plugin */}
}

/// FCM background/terminated handler. Runs in its OWN isolate, so it must
/// initialise Firebase itself, then it turns the data push into a local
/// notification. Must be a top-level function annotated for AOT entry.
@pragma('vm:entry-point')
Future<void> _fcmBackgroundHandler(RemoteMessage message) async {
  try {
    await Firebase.initializeApp();
    await handleFcmData(message.data,
        systemShown: message.notification != null);
  } catch (_) {/* best-effort */}
}

/// On Windows, the files Aluta was started with ("Send to -> Aluta").
List<String> _launchArgs = const [];

void main(List<String> args) async {
  _launchArgs = args;
  final binding = WidgetsFlutterBinding.ensureInitialized();
  // Windows: every just_audio player (music, Listen Together, voice notes,
  // tones) plays through media_kit. Phones and the web keep their own.
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows) {
    JustAudioMediaKit.ensureInitialized(windows: true, linux: false);
  }
  ErrorLog.start(); // computers: failures leave a trace
  // A widget that fails to build in a release app shows Flutter's grey
  // error box — a whitish flash mid-transition. Draw nothing instead (the
  // error is still reported); the next frame normally builds it fine.
  if (kReleaseMode) {
    ErrorWidget.builder = (_) => const SizedBox.shrink();
  }
  // Hold the native launch logo until the splash has its logo decoded
  // (SplashScreen lifts it), with a safety net so it can never get stuck.
  // Not on the web: web/index.html has its own intro (faded out on the
  // first frame), and the package's web removal needs a script that page
  // doesn't have ("Did you forget to run flutter_native_splash:create?").
  if (!kIsWeb) {
    FlutterNativeSplash.preserve(widgetsBinding: binding);
    Future.delayed(const Duration(seconds: 4), _liftNativeSplash);
  }
  // Computers: the settings file whole again before anything reads it.
  await PrefsGuard.check();
  // My Vibration choice, read before the first tap can buzz.
  unawaited(Haptics.init());
  // Which Aluta this is, on every request (the server answers each build
  // in a form it can show).
  unawaited(ApiService.warmClientBuild());
  // My text style (and the plan that unlocks Harmony) before the first
  // screens paint.
  unawaited(warmPrefsNow().then((_) {
    PlanLimits.instance.restore();
    TextStylePref.instance.start();
    // A phone that struggles gets the lighter Ozily (measured, remembered).
    PerfMode.start();
  }));
  // Floating cards (desktop emoji / reaction pickers) grow out of where
  // the click that opened them landed.
  startPointerTracking();
  // Paint the app (its splash) AS SOON AS POSSIBLE. Only Sentry wraps runApp, so
  // it still installs capture of BOTH uncaught Flutter framework errors and
  // async (PlatformDispatcher / zone) errors. Everything heavy — the audio
  // foreground service, notification channels, Firebase/FCM, and the auth +
  // metadata warm-up — is deferred to _bootstrapServices(), which runs AFTER the
  // first frame.
  //
  // WHY: previously all of that was awaited BEFORE runApp, so `runApp` (and thus
  // the first Flutter frame) didn't happen until a chain of first-time native
  // binds + cold-network calls finished. On a cold first-post-install launch
  // that left the screen frozen on the native launch image long enough to read
  // as "app not responding" (ANR). The splash — a live, animating Flutter frame
  // — now shows immediately and gates entry to Home on the bootstrap instead.
  // Riverpod's scope wraps everything. We pass OUR container (the same one
  // non-widget code uses via `providerContainer`) so widget `ref` and that
  // container share a single state tree. The provider-package ThemeProvider
  // stays untouched inside it.
  Widget appRoot() => rp.UncontrolledProviderScope(
        container: providerContainer,
        child: ChangeNotifierProvider(
          create: (_) {
            final p = ThemeProvider();
            TextStylePref.instance.shown.addListener(p.repaint);
            return p;
          },
          child: const MyApp(),
        ),
      );

  // Sentry DSN. Supply at build time:
  //   --dart-define=SENTRY_DSN=https://<key>@<org>.ingest.sentry.io/<id>
  const sentryDsn = String.fromEnvironment('SENTRY_DSN', defaultValue: '');
  if (sentryDsn.isEmpty) {
    // No DSN → Sentry would be inert anyway (it sends nothing). Skip its native
    // init entirely so the FIRST FRAME paints without waiting on a pre-frame
    // MethodChannel. This matters most on a cold first-launch right after an
    // APK update, when Android is busy re-optimising (dexopt) and every native
    // call is slow — shaving the last pre-frame work reduces the "not
    // responding" window. When a real DSN is provided we wrap runApp as before
    // so startup errors are still captured.
    runApp(appRoot());
  } else {
    await SentryFlutter.init(
      (options) {
        options.dsn = sentryDsn;
        // Errors only — no performance tracing — to keep it lightweight.
        options.tracesSampleRate = 0.0;
      },
      appRunner: () => runApp(appRoot()),
    );
  }
  // Head start on the heavy init while the splash paints; the splash awaits the
  // same (memoised) future before navigating on to Home.
  _bootstrapServices();
}

/// Heavy, one-time app bootstrap — the native + network initialisation that used
/// to block the first frame. Runs AFTER runApp so a cold first launch shows the
/// (responsive) splash instead of a frozen native image. Memoised so the splash
/// can await the very same run; every step is guarded so one failure never
/// blocks the rest, and none of it is required to render the splash itself.
Future<void>? _bootstrapFuture;
Future<void> _bootstrapServices() {
  return _bootstrapFuture ??= () async {
    // Windows: Aluta's soft emoji (downloaded once, in the background).
    unawaited(EmojiFont.init());
    // Push notifications (Android/iOS only) are NOT needed for the first
    // screen — set up alongside, without holding the splash (Firebase and
    // its permission ask could take seconds). The push sign-up waits for
    // it on its own (FcmService.firebaseSettled). Firebase reads its config
    // from android/app/google-services.json; if that isn't set up, this
    // fails softly and the app still runs (WebSocket-only delivery).
    Future<void> step(Future<void> Function() f) async {
      try {
        await f();
      } catch (_) {/* never block launch on one of these */}
    }

    final notifications = step(() async {
      await initNotifications();
      listenForInlineRepliesHere();
    });
    unawaited(() async {
      // (Its foreground pushes are shown through the notifications set up
      // just above.)
      await notifications;
      if (fcmSupported) {
        try {
          await Firebase.initializeApp();
          FirebaseMessaging.onBackgroundMessage(_fcmBackgroundHandler);
          await FcmService.instance.init();
        } catch (_) {/* Firebase not configured yet — non-fatal */}
      }
      final fcmSettled = FcmService.instance.firebaseSettled;
      if (!fcmSettled.isCompleted) fcmSettled.complete();
    }());
    // What the first screen needs — side by side, not one after another
    // (the splash waited for each in turn).
    await Future.wait([
      // Media session (car / Bluetooth / lock-screen controls + the
      // foreground service that keeps the app alive & online while music
      // plays) — before the player restores the last song.
      step(initAudioService),
      // Saved chat wallpapers, before any chat paints (otherwise a chat
      // shows the built-in default for a beat, then swaps to the chosen one).
      step(loadChatBackground),
      notifications,
      // My Wallet Diary's folder, known before any diary opens.
      step(() => WalletVault.diaryDir()),
      // Backed-up song-detail edits, so custom titles/artists show at once.
      step(metadataStore.load),
      // Phone-book names in memory before the chat list paints (no
      // registered name first, then a snap to "My wife"). Snapshot first,
      // account backup on a fresh install.
      step(() => ContactNames.instance
          .prime()
          .timeout(const Duration(seconds: 4), onTimeout: () {})),
      // The in-memory auth caches (access token + API origin), so the first
      // protected avatar/image frame in Home can attach the auth header
      // (otherwise a cold-start frame could 401), scoped to our host.
      step(warmMediaAuth),
    ]);
    // Start listening for images shared into Aluta while it's running (Android/
    // iOS only; a no-op elsewhere).
    _listenForSharedMedia();
    // Windows: files dragged onto Aluta or sent to it from File Explorer
    // ("Send to -> Aluta") ask "Where should this go?" like Android shares.
    WindowsIntake.start(_launchArgs,
        surface: () => navigatorKey.currentState?.popUntil((r) => r.isFirst));
    // Web only: watch for a newer deployed build and offer a "Reload" banner so
    // the open tab doesn't keep running stale assets. No-op off the web.
    WebUpdateChecker.instance.start(scaffoldMessengerKey);
  }();
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  ThemeData _buildTheme(ColorScheme scheme) {
    // Windows: emoji fall back to Aluta's soft Noto set (see EmojiFont).
    return EmojiFont.applyTo(TextStylePref.apply(ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      // Android 14+: swiping back from the edge shows the page behind
      // peeking in BEFORE you let go (predictive back); older Androids get
      // the same calm zoom as before. iOS keeps its native swipe.
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
      }),
      appBarTheme: AppBarTheme(
        // Clear at rest; once content scrolls under it the bar takes a soft
        // frosted tone (no shadow, no tint shift) — headers stop looking
        // like solid blocks, and you can tell the list is scrolled.
        backgroundColor: WidgetStateColor.resolveWith((states) =>
            states.contains(WidgetState.scrolledUnder)
                ? Color.alphaBlend(
                    scheme.primary.withValues(alpha: 0.035),
                    scheme.surfaceContainer)
                : scheme.surface),
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
      ),
      // Text buttons are WORDS in the accent → the readable ink on dark
      // (a washed tint of a deep accent); filled buttons keep its strength.
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: accentInk(scheme)),
      ),
      tabBarTheme: TabBarThemeData(labelColor: accentInk(scheme)),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          minimumSize: const Size.fromHeight(50),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Radii.lg),
          ),
          textStyle: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerHighest.withAlpha(80),
        contentPadding: const EdgeInsets.symmetric(
          vertical: 14,
          horizontal: 16,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.md),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.md),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.md),
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.md),
          borderSide: BorderSide(color: scheme.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(Radii.md),
          borderSide: BorderSide(color: scheme.error, width: 2),
        ),
        labelStyle: TextStyle(color: scheme.onSurfaceVariant),
        hintStyle: TextStyle(
          color: scheme.onSurfaceVariant.withAlpha(150),
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.lg),
          side: BorderSide(color: scheme.outlineVariant.withAlpha(80)),
        ),
        color: scheme.surface,
      ),
      bottomAppBarTheme: BottomAppBarThemeData(
        color: scheme.inverseSurface,
        elevation: 0,
      ),
      // One card language for every AlertDialog in the app: rounded, on-surface,
      // soft-bordered, with brand-weighted title/body text.
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: Depth.high,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Radii.xxl),
          side: BorderSide(color: scheme.primary.withAlpha(130)),
        ),
        insetPadding:
            const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 18,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: TextStyle(
          color: scheme.onSurface.withAlpha(225),
          fontSize: 14,
          height: 1.45,
        ),
      ),
      // Thin red accent margin on modal bottom sheets, matching the dialogs
      // and the custom popups.
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.xl)),
          side: BorderSide(color: scheme.primary.withAlpha(130)),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Radii.lg),
          ),
        ),
      ),
    ), TextStylePref.instance.shown.value));
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<ThemeProvider>(
      builder: (context, themeProvider, child) {
        // Deliberate red-and-black brand palette (logo is red + black). We start
        // from a seed for harmonised secondary/tertiary tones, then override the
        // primary + surfaces so light mode reads crisp and vivid instead of the
        // washed-out pink/maroon that Material's default tonal mapping produces.
        //
        // App accent (personalization): the default brand red keeps every value
        // below exactly. Any other preset re-derives ONLY the primary family
        // from the chosen accent — surfaces / neutrals stay brand-tuned, so the
        // dark, intimate identity is preserved while the accent shifts.
        final accent = themeProvider.accent;
        final bool customAccent =
            accent.toARGB32() != ThemeProvider.defaultAccent.toARGB32();
        final ColorScheme? lightP = customAccent
            ? ColorScheme.fromSeed(
                seedColor: accent, brightness: Brightness.light)
            : null;
        final ColorScheme? darkP = customAccent
            ? ColorScheme.fromSeed(
                seedColor: accent, brightness: Brightness.dark)
            : null;
        // Very pale picks (butter, petal, neon yellow…) would vanish as text
        // on the light surface — deepen them a touch for light mode only.
        final lightAccent = accent.computeLuminance() > 0.55
            ? Color.lerp(accent, Colors.black, 0.28)!
            : accent;
        final lightScheme = ColorScheme.fromSeed(
          seedColor: const Color(0xFFD90429),
          brightness: Brightness.light,
        ).copyWith(
          // Use the EXACT chosen accent (like Our Space) so a vivid pick stays
          // vivid, instead of Material's tone-mapped (muted) seed primary.
          primary: customAccent ? lightAccent : const Color(0xFFD90429),
          // Three-tier ink: white on darkish, graphite on normal, black on
          // shining accents (see readableOn).
          onPrimary: customAccent ? readableOn(lightAccent) : Colors.white,
          primaryContainer: lightP?.primaryContainer ?? const Color(0xFFFFDAD7),
          onPrimaryContainer:
              lightP?.onPrimaryContainer ?? const Color(0xFF40000A),
          secondary: const Color(0xFF201A1B), // near-black accent
          onSecondary: Colors.white,
          secondaryContainer: const Color(0xFFFFE1DE),
          onSecondaryContainer: const Color(0xFF2A1416),
          // Clean, near-neutral warm surfaces — kills the lavender/pink cast.
          surface: const Color(0xFFFFFBFB),
          onSurface: const Color(0xFF1A1416),
          surfaceContainerLowest: Colors.white,
          surfaceContainerLow: const Color(0xFFFBF3F3),
          surfaceContainer: const Color(0xFFF6EDED),
          surfaceContainerHigh: const Color(0xFFF0E7E7),
          surfaceContainerHighest: const Color(0xFFEAE1E1),
          onSurfaceVariant: const Color(0xFF4E4547),
          outline: const Color(0xFF847173),
          outlineVariant: const Color(0xFFD8C9CA),
          inverseSurface: const Color(0xFF201A1B), // near-black footer
          onInverseSurface: const Color(0xFFFBEEEE),
        );
        final darkScheme = ColorScheme.fromSeed(
          seedColor: const Color(0xFFD90429),
          brightness: Brightness.dark,
        ).copyWith(
          // Exact accent here too — a neon stays neon on the dark surface.
          // Default = the EXACT Aluta red, same as its swatch and as every
          // other accent is used on dark. (It used to be #FF5A5F — which is
          // exactly the *Coral* swatch — so in dark mode "Aluta red" painted
          // the app coral/pinkish while "Crimson" looked deeper: swapped.)
          // Fills keep the accent's full strength; WORDS / thin icons in the
          // accent use accentInk() — a washed tint that reads on near-black.
          primary: customAccent ? accent : ThemeProvider.defaultAccent,
          onPrimary: customAccent ? readableOn(accent) : Colors.white,
          primaryContainer: darkP?.primaryContainer ?? const Color(0xFF8E1420),
          onPrimaryContainer:
              darkP?.onPrimaryContainer ?? const Color(0xFFFFDAD7),
          secondary: const Color(0xFFE7BDBD),
          // True near-black surfaces so the red accents spark.
          surface: const Color(0xFF141011),
          onSurface: const Color(0xFFF1E4E4),
          surfaceContainerLowest: const Color(0xFF0E0B0C),
          surfaceContainerLow: const Color(0xFF1B1617),
          surfaceContainer: const Color(0xFF201A1B),
          surfaceContainerHigh: const Color(0xFF2B2324),
          surfaceContainerHighest: const Color(0xFF362C2E),
          onSurfaceVariant: const Color(0xFFD6C4C5),
          outline: const Color(0xFF9E8E8F),
          outlineVariant: const Color(0xFF4E4344),
        );

        return MaterialApp(
          navigatorKey: navigatorKey,
          // Closes the forms a wallet opened when it locks.
          navigatorObservers: [WalletLock.observer],
          scaffoldMessengerKey: scaffoldMessengerKey,
          debugShowCheckedModeBanner: false,
          // Let lists be dragged with a mouse / trackpad on web + desktop
          // (Flutter disables mouse drag-scrolling by default there, which made
          // the Circle friend list feel unscrollable on the web build).
          scrollBehavior: const _AppScrollBehavior(),
          title: 'Ozily',
          theme: _buildTheme(lightScheme),
          darkTheme: _buildTheme(darkScheme),
          themeMode: themeProvider.themeMode,
          // Record every tap's position app-wide so any popup opened right after
          // genies out of / back into that exact button/tile (see showAppPopup).
          // The phone's font-size setting still applies, but within a band
          // (85–115 %) the layouts are designed for: a huge system font used
          // to push the song title and feel strip out of the music page (and
          // squeeze other screens) on some phones.
          builder: (context, child) {
            final mq = MediaQuery.of(context);
            return MediaQuery(
              data: mq.copyWith(
                textScaler: mq.textScaler
                    .clamp(minScaleFactor: 0.85, maxScaleFactor: 1.15),
              ),
              child: GlobalTapOrigin(
                child: BusyOverlay(child: child ?? const SizedBox.shrink()),
              ),
            );
          },
          // Use `home:` (not initialRoute) so the root stack is a single route.
          // With initialRoute: '/splash', Flutter also generates a route for '/'
          // (the unknown-route "Page not found") and puts it underneath — which
          // is what a back-swipe from Home was revealing.
          home: const SplashScreen(),
          onGenerateRoute: (settings) {
            switch (settings.name) {
              case SplashScreen.routeName:
                return _fade(const SplashScreen());
              case LoginPage.routeName:
                return _fade(const LoginPage());
              case RegisterPage.routeName:
                return _slide(const RegisterPage());
              case AuthPage.routeName:
                return _fade(const AuthPage());
              case LockScreen.routeName:
                return _fade(const LockScreen());
              case PreloadScreen.routeName:
                return _fade(const PreloadScreen());
              case HomePage.routeName:
                return _fade(const HomePage());
              case ChatPage.routeName:
                final args = settings.arguments as Map<String, dynamic>;
                return _slide(ChatPage(
                  textColor: Theme.of(navigatorKey.currentContext!).colorScheme.onSurface,
                  friendId: args['friendId'],
                  friendName: args['friendName'],
                  friendAvatar: (args['friendAvatar'] as String?) ?? '',
                ));
              case MusicControls.routeName:
                return _slide(MusicControls(
                  textColor: Theme.of(navigatorKey.currentContext!).colorScheme.onSurface,
                ));
              default:
                return _fade(const Scaffold(
                  body: Center(child: Text('Page not found')),
                ));
            }
          },
        );
      },
    );
  }

  PageRoute _fade(Widget page) => PageRouteBuilder(
    pageBuilder: (ctx, anim, sanim) => page,
    transitionsBuilder: (ctx, anim, sanim, child) =>
        FadeTransition(opacity: anim, child: child),
    transitionDuration: Motion.standard,
  );

  PageRoute _slide(Widget page) => PageRouteBuilder(
    pageBuilder: (ctx, anim, sanim) => page,
    transitionsBuilder: (ctx, anim, sanim, child) => SlideTransition(
      position: Tween<Offset>(
        begin: const Offset(1, 0),
        end: Offset.zero,
      ).animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
      child: child,
    ),
    transitionDuration: Motion.emphasized,
  );
}

class SplashScreen extends StatefulWidget {
  static const routeName = '/splash';
  const SplashScreen({super.key});

  @override
  SplashScreenState createState() => SplashScreenState();
}

/// Native launch mark on Android: the 864px splash canvas shows as 288dp with
/// the mark 126dp wide. logo.png's mark fills 65.8% of its frame, so 191.5dp
/// of logo.png lines up exactly with what the user saw the instant they
/// tapped the icon. The splash starts there, so the handoff has no jump.
const double _kNativeLogo = 191.5;

bool _nativeSplashUp = true;
void _liftNativeSplash() {
  if (!_nativeSplashUp) return;
  _nativeSplashUp = false;
  if (kIsWeb) return; // never held on the web (see main)
  FlutterNativeSplash.remove();
}
const double _kLogo = 120;
// Column below the logo: gap 18 + title 46 + gap 8 + tagline 24 + gap 34 +
// loader 30 → the logo's resting centre sits 80px above the screen centre.
const double _kLogoRise = 80;

class SplashScreenState extends State<SplashScreen>
    with TickerProviderStateMixin {
  // One timeline from the tap: heartbeat → burst → logo glides up with a 3D
  // turn → wordmark flips in letter by letter → tagline → living field →
  // equalizer. Then a soft fade-out so the next screen never overlaps it.
  AnimationController? _entranceMade;
  AnimationController get _entrance =>
      _entranceMade ??= (AnimationController(
      vsync: this, duration: const Duration(milliseconds: 2300)));
  AnimationController? _pulseMade;
  AnimationController get _pulse =>
      _pulseMade ??= (AnimationController(
      vsync: this, duration: const Duration(milliseconds: 2200)));
  AnimationController? _eqMade;
  AnimationController get _eq =>
      _eqMade ??= (AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1100)));
  AnimationController? _exitMade;
  AnimationController get _exit =>
      _exitMade ??= (AnimationController(
      vsync: this, duration: Motion.emphasized));
  late final Animation<double> _beat = CurvedAnimation(
      parent: _entrance, curve: const Interval(0.03, 0.24));
  late final Animation<double> _burst = CurvedAnimation(
      parent: _entrance, curve: const Interval(0.08, 0.66));
  late final Animation<double> _glide = CurvedAnimation(
      parent: _entrance,
      curve: const Interval(0.22, 0.52, curve: Curves.easeInOutCubic));
  late final Animation<double> _titleAnim = CurvedAnimation(
      parent: _entrance, curve: const Interval(0.42, 0.74));
  late final Animation<double> _taglineAnim = CurvedAnimation(
      parent: _entrance,
      curve: const Interval(0.58, 0.86, curve: Curves.easeOut));
  late final Animation<double> _fieldAnim = CurvedAnimation(
      parent: _entrance,
      curve: const Interval(0.3, 0.85, curve: Curves.easeOut));
  late final Animation<double> _spinAnim = CurvedAnimation(
      parent: _entrance,
      curve: const Interval(0.82, 1.0, curve: Curves.easeOut));
  bool _started = false;

  // Which opening plays this time (decided once the phone's motion setting
  // is known): the full one in a style, or the quick fade.
  SplashPlan _plan = const SplashPlan.full(SplashStyle.heartbeat);
  SplashStyle get _style => _plan.style;
  bool get _heartbeat => !_plan.quick && _style == SplashStyle.heartbeat;

  // The line under the name changes from one splash to the next (like the
  // greetings) — never the same twice in a row. A phone set to Swahili sees
  // mostly Swahili lines, with an English one now and then; others the
  // reverse.
  static const _linesEn = [
    'Closer, cozily',
    'Your people, your playlist',
    'Chat it. Play it. Keep it close.',
    'Same song, same heart',
    'Small circle, big heart',
    'Kept close, kept yours',
    'Where your people hum along',
    'The cozy side of chat',
  ];
  static const _linesSw = [
    'Wako, kwa upendo',
    'Siri yako, salama yako',
    'Wimbo mmoja, moyo mmoja',
    'Ongea karibu, sikiliza pamoja',
    'Moyo kwa moyo',
    'Ukaribu wa kweli',
    'Pamoja, kwa raha zetu',
    'Karibu, kwa ajili yako',
  ];
  static const _kLastLine = 'splash_last_line';
  // Picked once the saved settings are ready (see didChangeDependencies):
  // on a cold start they can arrive a moment after the first frame.
  String? _taglineV;
  String get _tagline => _taglineV ??= _pickTagline();
  // One of Ozily's days: the splash dresses for it (snow and a Santa hat at
  // Christmas, confetti at New Year, hearts on Valentine's…).
  late final OzilyDay? _day = specialDayOn(DateTime.now());
  // Your own birthday (saved month/day; only you see it): confetti and a
  // greeting by name, ahead of any other day.
  bool _myBirthday = PersonalDays.isMyBirthday();
  // What's waiting, under the line: "💬 3 new messages", or "Connecting…" /
  // "Offline · opening what's saved". Counts only, never names, and never
  // when the app is behind its fingerprint lock.
  String? _note;
  bool _noteQuiet = false;
  // The sound logo: once, as the red dot lands (full opening only).
  bool _chimed = false;
  bool _openedForCall = false;
  void _chimeWhenDotLands() {
    // The chime's last note (0.44 s in) lands with the dot (~72% of the
    // 2.3 s opening), so it starts a little before.
    if (_chimed || _entrance.value < 0.53) return;
    _chimed = true;
    // (Only listened to when the phone allows motion.)
    if (!_plan.quick && !_openedForCall) OpeningChime.play();
  }

  String _pickTagline() {
    final rnd = math.Random();
    final sw = WidgetsBinding.instance.platformDispatcher.locale.languageCode
        .toLowerCase() == 'sw';
    // Your birthday first: a greeting by name, every open that day.
    if (PersonalDays.isMyBirthday()) {
      final full = (prefsNow?.getString('username') ?? '').trim();
      final first = full.isEmpty ? '' : full.split(RegExp(r'\s+')).first;
      final to = first.isEmpty ? '' : ', $first';
      return sw ? 'Heri ya kuzaliwa$to 🎂' : 'Happy birthday$to 🎂';
    }
    // One of Ozily's days: its greeting is the line, every open that day.
    final day = specialDayOn(DateTime.now());
    if (day != null) return day.greeting(sw: sw);
    final home = sw ? _linesSw : _linesEn;
    final other = sw ? _linesEn : _linesSw;
    var pool = rnd.nextDouble() < 0.75 ? home : other;
    // Reopening into an Our Space (see HomePage's resume): a love line.
    final place = prefsNow?.getString('resume_place') ?? '';
    final at = prefsNow?.getInt('resume_at') ?? 0;
    if (place.startsWith('space:') &&
        DateTime.now().millisecondsSinceEpoch - at <
            const Duration(hours: 12).inMilliseconds) {
      pool = sw
          ? const ['Moyo kwa moyo', 'Wimbo mmoja, moyo mmoja',
              'Same song, same heart']
          : const ['Same song, same heart', 'Moyo kwa moyo',
              'Wimbo mmoja, moyo mmoja'];
    }
    final last = prefsNow?.getString(_kLastLine);
    final choices = pool.where((l) => l != last).toList();
    final line = choices[rnd.nextInt(choices.length)];
    prefsNow?.setString(_kLastLine, line);
    return line;
  }

  // Fade + rise-up entrance for a widget, driven by [a].
  Widget _rise(Animation<double> a, double dy, Widget child) {
    return AnimatedBuilder(
      animation: a,
      builder: (_, c) {
        final v = a.value.clamp(0.0, 1.0);
        return Opacity(
          opacity: v,
          child:
              Transform.translate(offset: Offset(0, (1 - v) * dy), child: c),
        );
      },
      child: child,
    );
  }

  // lub-dub: two quick swells, the second smaller, like a real heartbeat.
  double _beatScale(double t) {
    if (t <= 0 || t >= 1) return 1;
    final a = math.sin((t / 0.45).clamp(0.0, 1.0) * math.pi) * 0.075;
    final b = t > 0.5 ? math.sin(((t - 0.5) / 0.4).clamp(0.0, 1.0) * math.pi) * 0.045 : 0.0;
    return 1 + a + b;
  }

  // The logo, from the native launch spot to its place above the wordmark.
  Widget _logoLayer(ColorScheme scheme) {
    return AnimatedBuilder(
      // (The equaliser's beat only matters to the equaliser opening.)
      animation: Listenable.merge([
        _entrance,
        _pulse,
        _exit,
        if (_style == SplashStyle.equaliser && !_plan.quick) _eq,
      ]),
      builder: (_, child) {
        // Unfurl: the logo rises like a flame, overshooting a touch.
        final g = _style == SplashStyle.unfurl && !_plan.quick
            ? Curves.easeOutBack.transform(_glide.value)
            : _glide.value;
        final size = _kNativeLogo + (_kLogo - _kNativeLogo) * g;
        final ignite = (_entrance.value / 0.18).clamp(0.0, 1.0);
        final glow = ignite * (0.22 + _pulse.value * 0.38);
        // Heartbeat: a half-turn of depth while it travels, settling flat.
        final tilt = _heartbeat ? math.sin(g * math.pi) * 0.42 : 0.0;
        final m = Matrix4.identity()
          ..setEntry(3, 2, 0.0012)
          ..rotateY(tilt)
          ..rotateX(-tilt * 0.25);
        return Center(
          child: Transform.translate(
            offset: Offset(0, -_kLogoRise * g),
            child: Transform(
              alignment: Alignment.center,
              transform: m,
              child: Transform.scale(
                scale: _heartbeat ? _beatScale(_beat.value) : 1.0,
                child: SizedBox(
                  width: size,
                  height: size,
                  child: Stack(
                    fit: StackFit.expand,
                    clipBehavior: Clip.none,
                    children: [
                      // The glow behind the logo: blurred ONCE into its own
                      // layer at full strength; its breathing is only an
                      // opacity over that cached picture (the blur used to
                      // be redrawn every frame the splash was up).
                      Opacity(
                        opacity: (glow / 0.6).clamp(0.0, 1.0),
                        child: RepaintBoundary(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color:
                                      scheme.primary.withValues(alpha: 0.54),
                                  // (Fixed once the logo has glided in.)
                                  blurRadius: Depth.xl +
                                      (20 * (1 - g)).roundToDouble(),
                                  spreadRadius: -(size * 0.12).roundToDouble(),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      RepaintBoundary(
                  child: _withDayLook(g, _style == SplashStyle.equaliser && !_plan.quick
                      ? Stack(fit: StackFit.expand, children: [
                          child!,
                          CustomPaint(
                            painter: _DotBarsPainter(
                              // Dance from 25% to 90% of the opening, from
                              // and back to still dots.
                              amount: math.sin(math.pi *
                                  ((_entrance.value - 0.25) / 0.65)
                                      .clamp(0.0, 1.0)),
                              phase: _eq.value,
                            ),
                          ),
                        ])
                      : child!),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
      child: Hero(
        tag: kOzilyLogoHero,
        child: Image.asset(
          'assets/images/logo.png',
          gaplessPlayback: true,
          errorBuilder: (_, _, _) =>
              Icon(Icons.forum_rounded, size: 72, color: accentInk(scheme)),
        ),
      ),
    );
  }

  /// What the logo wears on the day (a Santa hat at Christmas, the Eid
  /// crescent): it arrives as the logo settles, and leaves with the rest
  /// while the logo glides on into the next screen.
  Widget _withDayLook(double glide, Widget logo) {
    final day = _day;
    if (day == null || !DayOnLogoPainter.wears(day)) return logo;
    final appear = ((glide - 0.7) / 0.3).clamp(0.0, 1.0) *
        (1 - Curves.easeIn.transform(_exit.value));
    return Stack(fit: StackFit.expand, clipBehavior: Clip.none, children: [
      logo,
      IgnorePointer(
        child: CustomPaint(painter: DayOnLogoPainter(day, appear)),
      ),
    ]);
  }

  // Bloom: one red dot at the logo opens into a wide glow, then settles
  // into the soft light behind it.
  Widget _bloomLayer(ColorScheme scheme) {
    return AnimatedBuilder(
      animation: _entrance,
      builder: (context, _) {
        final t = Curves.easeOutCubic
            .transform((_entrance.value / 0.6).clamp(0.0, 1.0));
        final sz = MediaQuery.sizeOf(context);
        final r = 6 + t * sz.longestSide * 0.75;
        final g = _glide.value;
        return Center(
          child: Transform.translate(
            offset: Offset(0, -_kLogoRise * g),
            // Bigger than the screen at the end, so it may overflow.
            child: OverflowBox(
              maxWidth: double.infinity,
              maxHeight: double.infinity,
              child: Container(
                width: r * 2,
                height: r * 2,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(colors: [
                    // Ends faint: the logo is red too.
                    kOzilyRed.withValues(alpha: 0.85 - 0.73 * t),
                    scheme.primary.withValues(alpha: 0.35 * (1 - t)),
                    Colors.transparent,
                  ], stops: const [0.0, 0.55, 1.0]),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  // "Ozily", written in by the chosen opening: letters flip up (heartbeat),
  // hop up (unfurl), grow in (bloom), or a red drop writes them and lands on
  // the i (drop). The logo-red dot pops onto the i once it's in place.
  Widget _wordmark(ColorScheme scheme) {
    const word = kOzilyDotless;
    const fs = 36.0;
    final base = scheme.primary;
    final style = TextStyle(
      fontFamily: 'Nunito', // the dot is placed for Nunito's own i
      fontSize: fs,
      height: 1.2,
      fontWeight: kOzilyWeight,
      color: base,
      letterSpacing: 2,
      shadows: [
        Shadow(
          color: base.withValues(alpha: 0.55),
          blurRadius: Depth.lg,
        ),
      ],
    );
    // Each letter's width (with its spacing), and where the i's dot sits.
    final widths = <double>[];
    var baseline = 0.0, lineH = 0.0;
    for (var i = 0; i < word.length; i++) {
      final tp = TextPainter(
        text: TextSpan(text: word[i], style: style),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      )..layout();
      widths.add(tp.width);
      if (i == 2) {
        baseline = tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
        lineH = tp.height;
      }
      tp.dispose();
    }
    final dotRect = ozilyDotRect(0, baseline, fs);
    final total = widths.fold<double>(0, (a, w) => a + w);
    final left = <double>[];
    var x = 0.0;
    for (final w in widths) {
      left.add(x);
      x += w;
    }
    const boxH = 46.0;
    final top = (boxH - lineH) / 2; // the Row centres the letters
    final drop = _style == SplashStyle.drop;
    final dayMark = specialDayOn(DateTime.now())?.mark;

    Widget shaded(String ch) => ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (r) => LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color.lerp(base, Colors.white, 0.55)!,
              base,
              Color.lerp(base, Colors.black, 0.35)!,
            ],
            stops: const [0.0, 0.5, 1.0],
          ).createShader(r),
          child: Text(ch, style: style, textScaler: TextScaler.noScaling),
        );

    return SizedBox(
      height: boxH,
      width: total,
      child: AnimatedBuilder(
        animation: _titleAnim,
        builder: (_, _) {
          final v = _titleAnim.value;
          // The drop: sweeps left → right writing the letters (first 70%),
          // then hops back in an arc and becomes the i's dot.
          final sweep = (v / 0.7).clamp(0.0, 1.0);
          final dropX = -8 + (total + 12) * sweep;
          final letters = <Widget>[
            for (var i = 0; i < word.length; i++)
              Builder(builder: (_) {
                final t = drop
                    ? ((dropX - left[i]) / widths[i]).clamp(0.0, 1.0)
                    : ((v * 1.6) - i * 0.15).clamp(0.0, 1.0);
                final e = Curves.easeOutBack.transform(t);
                final glyph = shaded(word[i]);
                final Widget moved = switch (_style) {
                  SplashStyle.heartbeat => Transform(
                      alignment: Alignment.bottomCenter,
                      transform: Matrix4.identity()
                        ..setEntry(3, 2, 0.003)
                        ..rotateX((1 - e) * 1.35),
                      child: glyph,
                    ),
                  SplashStyle.unfurl => Transform.translate(
                      offset: Offset(0, (1 - e) * 22),
                      child: glyph,
                    ),
                  SplashStyle.bloom => Transform.scale(
                      scale: 0.6 + 0.4 * e,
                      child: glyph,
                    ),
                  SplashStyle.drop => glyph,
                  SplashStyle.equaliser => Transform.translate(
                      offset: Offset(0, (1 - e) * 10),
                      child: glyph,
                    ),
                };
                final letter = Opacity(opacity: t, child: moved);
                if (i != 2 || drop) return letter;
                // The red dot lands once the i is in place.
                final d = Curves.easeOutBack.transform(
                    ((v - 0.8125) / 0.1875).clamp(0.0, 1.0));
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    letter,
                    Positioned.fromRect(
                      rect: dotRect,
                      child: Transform.scale(
                        scale: d,
                        // On one of Ozily's days, the day's mark pops on.
                        child: dayMark == null
                            ? OzilyDot(size: dotRect.width)
                            : DayMarkGlyph(mark: dayMark, size: dotRect.width),
                      ),
                    ),
                  ],
                );
              }),
          ];
          final row = Row(mainAxisSize: MainAxisSize.min, children: letters);
          if (!drop) return Center(child: row);
          // Where the drop is: on the sweep it rides mid-letter; then it
          // arcs back to the i's dot.
          final land = ((v - 0.7) / 0.3).clamp(0.0, 1.0);
          final l = Curves.easeInOutCubic.transform(land);
          final midY = top + baseline - 0.3 * fs;
          final iDot = dotRect.shift(Offset(left[2], top));
          final cx = land == 0 ? dropX : dropX + (iDot.center.dx - dropX) * l;
          final cy = (land == 0 ? midY : midY + (iDot.center.dy - midY) * l) -
              math.sin(land * math.pi) * 22;
          final size = dotRect.width * (land == 0 ? 1.35 : 1.35 - 0.35 * l);
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(child: Center(child: row)),
              if (v > 0)
                Positioned(
                  left: cx - size / 2,
                  top: cy - size / 2,
                  width: size,
                  height: size,
                  // Landed on one of Ozily's days: it becomes the day's mark.
                  child: dayMark != null && land >= 1
                      ? DayMarkGlyph(mark: dayMark, size: size)
                      : OzilyDot(size: size),
                ),
            ],
          );
        },
      ),
    );
  }

  // A small live equalizer instead of a generic spinner: music is on its way.
  Widget _waitingChip(String text, bool quiet) {
    return Container(
      key: ValueKey(text),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: quiet ? 0.06 : 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
            color: Colors.white.withValues(alpha: quiet ? 0.10 : 0.18)),
      ),
      child: Text(
        text,
        maxLines: 1,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: Colors.white.withValues(alpha: quiet ? 0.6 : 0.9),
        ),
      ),
    );
  }

  Widget _equalizer(ColorScheme scheme) {
    // Painted in one go on its own layer (no layout, no blur per bar each
    // frame); a faint wider bar under each one keeps the soft glow.
    return FadeTransition(
      opacity: _spinAnim,
      child: RepaintBoundary(
        child: SizedBox(
          width: 46,
          height: 30,
          child: CustomPaint(
            painter: _SplashEqPainter(
                beat: _eq,
                top: Color.lerp(scheme.primary, Colors.white, 0.5)!,
                bottom: scheme.primary),
          ),
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    splashOnScreen.value++; // hide the busy loader while the splash is up
    // Route host-facing live-session notifications (e.g. "X left the session")
    // through the app's global overlay, so they show even when the Listen
    // Together popup is minimised. Set once; survives this screen's disposal.
    // Our Space storage full (server said 413 on a keepsake): one clear toast.
    // Hooked once per app run (the splash can be shown again after sign-out).
    if (!_spaceFullHooked) {
      _spaceFullHooked = true;
      SessionEvents.instance.spaceFull.addListener(() {
        final ctx = navigatorKey.currentContext;
        final open = SessionEvents.instance.openPlans;
        if (ctx != null) {
          showToast(ctx,
              'Our Space is full — remove a few moments, or make it bigger',
              type: ToastType.error,
              duration: const Duration(seconds: 6),
              actions: [
                if (open != null) ToastAction('Make it bigger', open),
              ]);
        }
      });
      // Call length from my plan: "1 minute left" / "call ended" lines.
      PlanLimits.instance.callNote.addListener(() {
        final ctx = navigatorKey.currentContext;
        final note = PlanLimits.instance.callNote.value;
        final open = SessionEvents.instance.openPlans;
        if (ctx == null || note == null) return;
        showToast(ctx, note,
            type: ToastType.info,
            duration: const Duration(seconds: 6),
            actions: [
              if (open != null && note.startsWith('Call ended'))
                ToastAction('See plans', open),
            ]);
      });
      // An extra Space while Together has run out: nothing is lost, it just
      // can't take new keepsakes until renewed.
      SessionEvents.instance.spaceReadOnly.addListener(() {
        final ctx = navigatorKey.currentContext;
        final open = SessionEvents.instance.openPlans;
        if (ctx != null) {
          showToast(ctx,
              'This Our Space is read-only until your plan is renewed — '
              'everything in it is safe',
              type: ToastType.info,
              duration: const Duration(seconds: 6),
              actions: [if (open != null) ToastAction('Renew', open)]);
        }
      });
    }
    liveHostNotify = (message) {
      final ctx = navigatorKey.currentContext;
      if (ctx != null) showToast(ctx, message, type: ToastType.info);
    };
    _checkLoginStatus();
    _pulse.repeat(reverse: true);
    _eq.repeat();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    // Keep the native launch logo up until our logo is decoded, then lift it
    // and start the timeline on the very same picture — no black blink.
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _plan = SplashPrefs.pick(reduceMotion: still);
    // A cold start can paint before the saved settings are read: wait for
    // them alongside the logo (never longer), then pick again with them —
    // today's opening, your birthday, the line.
    final hadPrefs = prefsNow != null;
    if (!still) {
      unawaited(OpeningChime.prepare());
      _entrance.addListener(_chimeWhenDotLands);
    }
    Future.wait<void>([
      precacheImage(const AssetImage('assets/images/logo.png'), context)
          .timeout(const Duration(milliseconds: 600), onTimeout: () {})
          .catchError((_) {}),
      if (!hadPrefs)
        warmPrefsNow()
            .timeout(const Duration(milliseconds: 600), onTimeout: () => null)
            .then((_) {}, onError: (_) {}),
    ]).whenComplete(() {
      _liftNativeSplash();
      if (!mounted) return;
      if (!hadPrefs && prefsNow != null) {
        setState(() {
          _plan = SplashPrefs.pick(reduceMotion: still);
          _myBirthday = PersonalDays.isMyBirthday();
          _taglineV = null;
        });
      }
      if (still) {
        _entrance.value = 1;
      } else if (_plan.quick) {
        // Already opened today: the same moves, in half a second (it still
        // starts from the launch screen's logo, so nothing jumps).
        _entrance.animateTo(1,
            duration: const Duration(milliseconds: 500),
            curve: Curves.easeOutCubic);
      } else {
        _entrance.forward();
        // Feel the heartbeat on phones.
        if (_heartbeat) {
          Future.delayed(const Duration(milliseconds: 90), () {
            if (mounted) Haptics.lightImpact();
          });
        }
      }
    });
  }

  /// [step]'s answer — or [other] when it fails, or says nothing for 6 s.
  static Future<T> orElse<T>(Future<T> step, T other) async {
    try {
      return await step.timeout(const Duration(seconds: 6));
    } catch (_) {
      return other;
    }
  }

  Future<void> _peekWaiting() async {
    final prefs = await warmPrefsNow();
    if (prefs == null || !(prefs.getBool('isLoggedIn') ?? false)) return;
    if (await BiometricService.instance.isEnabled()) return;
    void show(String text, {bool quiet = false}) {
      if (!mounted) return;
      setState(() {
        _note = text;
        _noteQuiet = quiet;
      });
    }

    try {
      final conn = await Connectivity().checkConnectivity();
      if (conn.every((r) => r == ConnectivityResult.none)) {
        show('Offline · opening what’s saved', quiet: true);
        return;
      }
    } catch (_) {}
    // A slow answer says so, instead of leaving the splash to guess.
    final slow = Timer(const Duration(milliseconds: 900), () {
      if (_note == null) show('Connecting…', quiet: true);
    });
    try {
      final api = ApiService();
      final res = await Future.wait([
        api.fetchUsers(),
        api.listConversations(),
      ]).timeout(const Duration(seconds: 3));
      var n = 0;
      for (final f in res[0]) {
        n += (f['unread_count'] as num?)?.toInt() ?? 0;
      }
      for (final c in res[1]) {
        // Muted groups stay quiet here too (as in Home's counts).
        final gid = (c['id'] as num?)?.toInt();
        if (c['is_group'] == true &&
            (gid == null || !GroupMeta.instance.isMuted(gid))) {
          n += (c['unread_count'] as num?)?.toInt() ?? 0;
        }
      }
      slow.cancel();
      if (n > 0) {
        show(n == 1 ? '💬 1 new message' : '💬 $n new messages');
      } else if (mounted && _note == 'Connecting…') {
        setState(() => _note = null);
      }
    } catch (e) {
      slow.cancel();
      // Still no answer: "Connecting…" stays true. Any other failure (an
      // expired sign-in, a server error) isn't "connecting" — clear it.
      if (e is! TimeoutException && mounted && _note == 'Connecting…') {
        setState(() => _note = null);
      }
    }
  }

  Future<void> _checkLoginStatus() async {
    // If the app was cold-launched from another app's Share sheet, grab the
    // shared image(s) now; HomePage presents the recipient picker once signed in.
    await consumeInitialSharedMedia()
        .timeout(const Duration(seconds: 3), onTimeout: () {});
    // Opened by Accept / a tap on a ringing call: every second counts — the
    // caller is waiting. Stop the banner from coming back, skip the brand
    // moment and the preload, and go straight to Home (which answers).
    // (Whatever goes wrong in any of these steps, the splash moves on.)
    final callLaunch = await orElse(consumeCallLaunchAction(), null);
    final forCall = callLaunch != null &&
        callLaunch.actionId != kCallDecline &&
        callLaunch.payload['group'] != true;
    if (!forCall) unawaited(_peekWaiting());
    if (forCall) _openedForCall = true;
    if (forCall) {
      unawaited(cancelCallNotification());
      // Straight to the call: today's full opening wasn't really seen.
      SplashPrefs.giveBack();
    }
    // Run the heavy service bootstrap WHILE this splash (a live, animating frame)
    // is on screen — not before runApp, where it froze the native launch image
    // on a cold first start. Wait for BOTH a short brand-minimum (no flash on
    // warm launches) and the bootstrap, but cap the bootstrap so a slow or
    // unreachable service can't pin the splash — it keeps finishing in the
    // background, and the pieces Home needs (auth + metadata) are quick + local.
    await Future.wait([
      _bootstrapServices()
          .timeout(Duration(seconds: forCall ? 4 : 8), onTimeout: () {})
          .catchError((_) {}),
      // Hold long enough for the whole entrance (heartbeat → burst → glide →
      // wordmark → tagline → field) to play before moving on.
      // (The quick fade needs only a moment.)
      if (!forCall)
        Future.delayed(Duration(milliseconds: _plan.quick ? 700 : 2400)),
    ]);
    if (!mounted) return;
    // Unreadable settings: as signed out — a sign-in page, never a splash
    // that stays for good.
    final prefs = await orElse<SharedPreferences?>(
        SharedPreferences.getInstance(), null);
    final isLoggedIn = prefs?.getBool('isLoggedIn') ?? false;
    // Signed in + quick-unlock enrolled → gate entry behind the biometric lock
    // screen. Otherwise fall straight through to Home (or Auth if signed out).
    // (No answer whether it's on: the lock screen, never straight in.)
    var bioLocked = isLoggedIn &&
        await orElse(BiometricService.instance.isEnabled(), true);
    // Opened by an incoming call (Accept or a tap on the ringing banner):
    // answer first, like a phone's lock screen — the lock returns when the
    // call ends (see call_lock.dart). Decline stays behind the lock.
    if (bioLocked && forCall) {
      bioLocked = false;
      lockBypassedForCall = true;
    }
    if (!mounted) return;
    // Bow out first, so the next screen arrives on black instead of sliding
    // over the wordmark.
    if (!forCall) {
      try {
        await _exit.forward().orCancel;
      } catch (_) {}
    }
    if (!mounted) return;
    Navigator.pushReplacementNamed(
      context,
      bioLocked
          ? LockScreen.routeName
          : (isLoggedIn
              // A call: straight to Home (it paints from cache and answers);
              // the preload's network refresh would only keep them waiting.
              ? (forCall ? HomePage.routeName : PreloadScreen.routeName)
              : AuthPage.routeName),
    );
  }

  @override
  void dispose() {
    splashOnScreen.value = (splashOnScreen.value - 1).clamp(0, 99);
    _entranceMade?.removeListener(_chimeWhenDotLands);
    OpeningChime.release();
    _entranceMade?.dispose(); // never made → nothing to stop
    _pulseMade?.dispose(); // never made → nothing to stop
    _eqMade?.dispose(); // never made → nothing to stop
    _exitMade?.dispose(); // never made → nothing to stop
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Splash is a pre-login brand surface → always brand red (accent-free),
    // in both light and dark modes.
    return BrandTheme(
      child: Builder(builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        return Scaffold(
          backgroundColor: Colors.black,
          // Everything but the logo bows out; the logo stays and glides on
          // into the next screen's logo (a Hero), so it never blinks.
          body: Stack(
            fit: StackFit.expand,
            children: [
          AnimatedBuilder(
            animation: _exit,
            builder: (_, child) {
              final e = Curves.easeIn.transform(_exit.value);
              return Opacity(
                opacity: 1 - e,
                child: Transform.scale(scale: 1 + 0.05 * e, child: child),
              );
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Soft red bloom from below, so the black has depth.
                FadeTransition(
                  opacity: _fieldAnim,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: const Alignment(0, 0.15),
                        radius: 0.95,
                        colors: [
                          scheme.primary.withValues(alpha: 0.16),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
                SplashParticles(
                    color: scheme.primary,
                    reveal: _fieldAnim,
                    // A phone that struggles: a thinner field.
                    count: PerfMode.savedLight ? 18 : 36),
                // The day's air: snow, confetti, hearts, petals, embers…
                if (_day != null || _myBirthday)
                  FadeTransition(
                    opacity: _fieldAnim,
                    child: DayAmbient(
                      day: _day,
                      birthday: _myBirthday,
                      still:
                          MediaQuery.maybeDisableAnimationsOf(context) ?? false,
                    ),
                  ),
                if (_style == SplashStyle.bloom && !_plan.quick)
                  _bloomLayer(scheme),
                SplashBurst(
                    progress: _heartbeat
                        ? _burst
                        : const AlwaysStoppedAnimation(0.0),
                    color: scheme.primary),
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: _kLogo), // the logo layer sits here
                      const SizedBox(height: 18),
                      // Its own layer: still once written, so the logo's
                      // breathing and the equaliser never redraw it.
                      RepaintBoundary(child: _wordmark(scheme)),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 24,
                        child: RepaintBoundary(child: _rise(
                          _taglineAnim,
                          12,
                          // Lines differ in length: a long one shrinks a
                          // little on a narrow phone instead of wrapping.
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                _tagline,
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 14.5,
                                  color: Colors.white.withValues(alpha: 0.82),
                                  letterSpacing: 1.4,
                                  fontStyle: FontStyle.italic,
                                ),
                              ),
                            ),
                          ),
                        )),
                      ),
                      SizedBox(
                        height: 34,
                        // Comes in with the line, never ahead of the logo.
                        child: FadeTransition(
                          opacity: _taglineAnim,
                          child: Center(
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 320),
                              child: _note == null
                                  ? const SizedBox.shrink()
                                  : _waitingChip(_note!, _noteQuiet),
                            ),
                          ),
                        ),
                      ),
                      _equalizer(scheme),
                    ],
                  ),
                ),
              ],
            ),
          ),
          _logoLayer(scheme),
            ],
          ),
        );
      }),
    );
  }
}

/// The waiting equaliser under the splash: five bars on [beat], painted.
class _SplashEqPainter extends CustomPainter {
  _SplashEqPainter(
      {required this.beat, required this.top, required this.bottom})
      : super(repaint: beat);

  final Animation<double> beat;
  final Color top, bottom;

  @override
  void paint(Canvas canvas, Size size) {
    const n = 5, w = 5.5;
    final gap = (size.width - n * w) / (n - 1);
    final shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [top, bottom],
    ).createShader(Offset.zero & size);
    final bar = Paint()..shader = shader;
    final glow = Paint()..color = bottom.withValues(alpha: 0.22);
    final v = beat.value;
    for (var i = 0; i < n; i++) {
      final h = 6 +
          22 *
              (0.5 +
                  0.5 *
                      math.sin(v * 2 * math.pi * (i.isEven ? 1 : 2) + i * 1.3));
      final x = i * (w + gap);
      final r = Rect.fromLTWH(x, size.height - h, w, h);
      canvas.drawRRect(
          RRect.fromRectAndRadius(r.inflate(1.5), const Radius.circular(4)),
          glow);
      canvas.drawRRect(
          RRect.fromRectAndRadius(r, const Radius.circular(3)), bar);
    }
  }

  @override
  bool shouldRepaint(_SplashEqPainter o) =>
      o.beat != beat || o.top != top || o.bottom != bottom;
}

/// The equaliser opening: the logo's three chat dots stretch into dancing
/// bars and shrink back into dots. Each bar is exactly a dot's width and,
/// with [amount] 0, exactly the dot — so it starts and ends seamlessly.
/// The dots' place in logo.png: centres at 40.0 / 47.6 / 55.2 % across,
/// 61.9 % down; 4.2 % wide.
class _DotBarsPainter extends CustomPainter {
  _DotBarsPainter({required this.amount, required this.phase});

  final double amount; // 0 = still dots … 1 = full dance
  final double phase; // 0..1, the equaliser's beat

  static const _xs = [0.4004, 0.4760, 0.5519];
  static const _cy = 0.619, _d = 0.042;
  // How far each bar may grow (in dot widths): the bubble's ribbon dips
  // lower on the right, so each stops short of it; the middle stays highest.
  static const _reach = [2.4, 2.9, 2.1];

  @override
  void paint(Canvas canvas, Size size) {
    if (amount <= 0) return;
    final d = _d * size.width;
    final bottom = _cy * size.height + d / 2;
    // Fades in over the logo's own dot as the dance starts (and out as it
    // ends), so the hand-over between the two can't be seen. Baked into the
    // colours: a paint's own alpha isn't applied to a shader everywhere.
    final a = (amount * 5).clamp(0.0, 1.0);
    final colors = [
      Color.lerp(kOzilyRed, Colors.white, 0.35)!.withValues(alpha: a),
      kOzilyRed.withValues(alpha: a),
      Color.lerp(kOzilyRed, Colors.black, 0.3)!.withValues(alpha: a),
    ];
    for (var i = 0; i < 3; i++) {
      // Each bar on its own rhythm; the middle one reaches highest.
      final wave = 0.5 +
          0.5 * math.sin(phase * 2 * math.pi * (i == 1 ? 2 : 1) + i * 1.9);
      final h = d + amount * d * _reach[i] * wave;
      final r = Rect.fromLTWH(_xs[i] * size.width - d / 2, bottom - h, d, h);
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, Radius.circular(d / 2)),
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: colors,
          ).createShader(r),
      );
    }
  }

  @override
  bool shouldRepaint(_DotBarsPainter old) =>
      old.amount != amount || old.phase != phase;
}

/// App-wide scroll behavior: enable drag-scrolling with every pointer kind so
/// mouse and trackpad users on web and desktop can drag lists (not just use the
/// wheel). Mouse-wheel scrolling keeps working as the Material default.
class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
        PointerDeviceKind.unknown,
      };
}
