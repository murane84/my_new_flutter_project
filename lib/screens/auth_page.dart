import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'theme_provider.dart';
import 'login_screen.dart';
import 'register_screen.dart';
import '../utils/brand_theme.dart';
import '../utils/radii.dart';
import '../utils/motion.dart';
import '../utils/depth.dart';
import '../widgets/ozily_wordmark.dart';

class AuthPage extends StatelessWidget {
  static const String routeName = '/auth';
  const AuthPage({super.key});

  @override
  Widget build(BuildContext context) {
    // Pre-login → always brand red, regardless of the in-app accent. The Builder
    // gives the body a context whose primary is the brand colour.
    return BrandTheme(
      child: Builder(builder: (context) {
    final themeProvider = Provider.of<ThemeProvider>(context);
    final scheme = Theme.of(context).colorScheme;
    final primary = scheme.primary;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // Dark: deep red → black. Light: soft red tint → white (bright).
    final gradColors = isDark
        ? [
            Color.lerp(primary, Colors.black, 0.25)!,
            Color.lerp(primary, Colors.black, 0.62)!,
            const Color(0xFF0B0505),
          ]
        : [
            Color.lerp(primary, Colors.white, 0.88)!,
            Color.lerp(primary, Colors.white, 0.96)!,
            Colors.white,
          ];

    final titleColor = isDark ? Colors.white : const Color(0xFF3A1210);
    final subColor =
        isDark ? Colors.white.withAlpha(205) : const Color(0xFF7A4A45);
    final iconColor = isDark ? Colors.white : primary;
    final wmColor = isDark ? Colors.white : primary;
    final wmOpacity = isDark ? 0.06 : 0.05;

    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          IconButton(
            icon: Icon(
              themeProvider.isDarkIn(context)
                  ? Icons.light_mode
                  : Icons.dark_mode,
              color: iconColor,
            ),
            onPressed: () => themeProvider.toggleFrom(context),
          ),
        ],
      ),
      body: Stack(
        children: [
          // ── Backdrop gradient ────────────────────────────────────────
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: gradColors,
                  stops: const [0.0, 0.55, 1.0],
                ),
              ),
            ),
          ),
          // ── Faint contained logo watermark ───────────────────────────
          Positioned.fill(
            child: Center(
              child: FractionallySizedBox(
                widthFactor: 0.9,
                heightFactor: 0.9,
                child: Opacity(
                  opacity: wmOpacity,
                  child: Image.asset(
                    'assets/images/logo.png',
                    fit: BoxFit.contain,
                    color: wmColor,
                    colorBlendMode: BlendMode.srcIn,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          ),
          // ── Content ──────────────────────────────────────────────────
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(32),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 380),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 104,
                        height: 104,
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withAlpha(isDark ? 70 : 40),
                              blurRadius: Depth.lg,
                              offset: const Offset(0, 10),
                            ),
                          ],
                        ),
                        // The splash's logo glides into this one.
                        child: Hero(
                          tag: kOzilyLogoHero,
                          child: Image.asset(
                            'assets/images/logo.png',
                            fit: BoxFit.contain,
                            errorBuilder: (_, _, _) => Icon(
                              Icons.forum_rounded,
                              size: 48,
                              color: primary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      // The name with the logo-red dot on the i.
                      OzilyWordmark(
                        fontSize: 42,
                        letterSpacing: 3,
                        colors: [
                          Color.lerp(titleColor, Colors.white, 0.25)!,
                          titleColor,
                          Color.lerp(titleColor, Colors.black, 0.3)!,
                        ],
                      ),
                      const SizedBox(height: 10),
                      // The promise (brand strategy): your people, close —
                      // in both of Aluta's languages.
                      Text(
                        'Your people, close',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: titleColor,
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.4,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Watu wako, karibu',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: subColor,
                          fontSize: 15,
                          fontStyle: FontStyle.italic,
                          letterSpacing: 0.4,
                        ),
                      ),
                      const SizedBox(height: 18),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 32),
                        child: Text(
                          'Nobody reaches you unless you’ve chosen each '
                          'other — and not even we can read your words.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: subColor,
                            fontSize: 13,
                            height: 1.45,
                          ),
                        ),
                      ),
                      const SizedBox(height: 40),
                      // Sign In — filled pill
                      SizedBox(
                        width: 220,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: isDark ? Colors.white : primary,
                            foregroundColor: isDark ? primary : Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(Radii.xxl),
                            ),
                            elevation: Depth.mid,
                            shadowColor: Colors.black.withAlpha(120),
                            textStyle: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          onPressed: () => Navigator.of(context)
                              .push(_fadeRoute(const LoginPage())),
                          child: const Text('Sign In'),
                        ),
                      ),
                      const SizedBox(height: 14),
                      // Create Account — outline pill
                      SizedBox(
                        width: 220,
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: isDark ? Colors.white : primary,
                            side: BorderSide(
                              color: isDark
                                  ? Colors.white.withAlpha(160)
                                  : primary.withAlpha(150),
                              width: 1.5,
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(Radii.xxl),
                            ),
                            textStyle: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          onPressed: () => Navigator.of(context)
                              .push(_fadeRoute(const RegisterPage())),
                          child: const Text('Create Account'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
      }),
    );
  }

  PageRouteBuilder _fadeRoute(Widget page) => PageRouteBuilder(
        transitionDuration: Motion.slow,
        pageBuilder: (ctx, anim, sanim) => page,
        transitionsBuilder: (ctx, anim, sanim, child) =>
            FadeTransition(opacity: anim, child: child),
      );
}
