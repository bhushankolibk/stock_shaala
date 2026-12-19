import 'dart:async';
import 'dart:math';

import 'package:google_mobile_ads/google_mobile_ads.dart';
import '../constants/app_constants.dart';

/// Wraps AdMob banner / interstitial / rewarded ad loading and display.
class AdService {
  InterstitialAd? _interstitial;
  RewardedAd? _rewarded;

  // Loaded ads expire server-side (interstitial ~1h, rewarded ~3h+); showing
  // an expired one fails, so treat them as stale a little before that.
  static const _interstitialTtl = Duration(minutes: 50);
  static const _rewardedTtl = Duration(hours: 2);
  static const _maxRetries = 6;

  DateTime? _interstitialLoadedAt;
  DateTime? _rewardedLoadedAt;
  bool _interstitialLoading = false;
  bool _rewardedLoading = false;
  int _interstitialAttempts = 0;
  int _rewardedAttempts = 0;

  /// Exponential backoff: 2s, 4s, 8s ... capped at 60s.
  Duration _backoff(int attempt) =>
      Duration(seconds: min(60, pow(2, attempt).toInt()));

  bool _fresh(DateTime? loadedAt, Duration ttl) =>
      loadedAt != null && DateTime.now().difference(loadedAt) < ttl;

  Future<void> init() => MobileAds.instance.initialize().then((_) {});

  /// Loads a single native ad rendered by the "listTileNative" Android
  /// factory (see ListTileNativeAdFactory.kt), styled to blend into the
  /// app's card-based feeds. Each call produces one ad — callers own and
  /// dispose the returned [NativeAd] themselves (see NativeAdCard).
  NativeAd createNativeAd({
    required void Function(NativeAd ad) onLoaded,
    required void Function() onFailed,
  }) {
    return NativeAd(
      adUnitId: AppConstants.admobAdvanceNativeId,
      factoryId: 'listTileNative',
      request: const AdRequest(),
      listener: NativeAdListener(
        onAdLoaded: (ad) => onLoaded(ad as NativeAd),
        onAdFailedToLoad: (ad, _) {
          ad.dispose();
          onFailed();
        },
      ),
    )..load();
  }

  /// Resolves an anchored adaptive banner size for [width] (dp), which gets
  /// better fill/eCPM than the fixed 320x50. Falls back to [AdSize.banner].
  Future<AdSize> adaptiveBannerSize(int width) async {
    final size =
        await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(width);
    return size ?? AdSize.banner;
  }

  /// Callers own the returned [BannerAd]. On failure the ad is disposed
  /// here and [onFailed] fires so the caller can retry.
  BannerAd createBannerAd({
    required AdSize size,
    required void Function() onLoaded,
    required void Function() onFailed,
  }) {
    return BannerAd(
      adUnitId: AppConstants.admobBannerId,
      size: size,
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (_) => onLoaded(),
        onAdFailedToLoad: (ad, _) {
          ad.dispose();
          onFailed();
        },
      ),
    )..load();
  }

  void loadInterstitial() {
    if (_interstitialLoading) return;
    if (_interstitial != null && _fresh(_interstitialLoadedAt, _interstitialTtl)) {
      return;
    }
    _interstitial?.dispose();
    _interstitial = null;
    _interstitialLoading = true;
    InterstitialAd.load(
      adUnitId: AppConstants.admobInterstitialId,
      request: const AdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (ad) {
          _interstitial = ad;
          _interstitialLoadedAt = DateTime.now();
          _interstitialLoading = false;
          _interstitialAttempts = 0;
        },
        onAdFailedToLoad: (_) {
          _interstitial = null;
          _interstitialLoading = false;
          if (_interstitialAttempts < _maxRetries) {
            final delay = _backoff(++_interstitialAttempts);
            Timer(delay, loadInterstitial);
          }
        },
      ),
    );
  }

  bool get _interstitialReady =>
      _interstitial != null && _fresh(_interstitialLoadedAt, _interstitialTtl);

  /// Shows the preloaded interstitial, if any. [onAdClosed] fires once the
  /// ad is dismissed or fails to show — pass it when the caller needs to
  /// wait for the ad to close before proceeding (e.g. navigating).
  void showInterstitialIfReady({void Function()? onAdClosed}) {
    if (!_interstitialReady) {
      loadInterstitial(); // refresh stale / missing ad for next time
      onAdClosed?.call();
      return;
    }
    final ad = _interstitial!;
    _interstitial = null;
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (a) {
        a.dispose();
        loadInterstitial();
        onAdClosed?.call();
      },
      onAdFailedToShowFullScreenContent: (a, _) {
        a.dispose();
        loadInterstitial();
        onAdClosed?.call();
      },
    );
    ad.show();
  }

  int _quickFeatureTaps = 0;

  /// Frequency-capped interstitial for tap-throughs into a feature hub
  /// (e.g. the home "Quick Features" grid). Showing a full-screen ad on
  /// every single tap tanks navigation feel and burns through inventory,
  /// so only every [everyNTaps]th tap even attempts one, and only when a
  /// preloaded ad is actually ready.
  ///
  /// Returns true if an ad was shown — the caller should navigate from
  /// [onAdClosed] instead of immediately, so the ad isn't skipped past.
  /// Returns false if this tap didn't trigger an ad (not the Nth tap, or
  /// none was ready) — the caller should navigate immediately instead.
  bool maybeShowQuickFeatureInterstitial({
    required void Function() onAdClosed,
    int everyNTaps = 5,
  }) {
    _quickFeatureTaps++;
    if (_quickFeatureTaps % everyNTaps != 0 || !_interstitialReady) {
      return false;
    }
    showInterstitialIfReady(onAdClosed: onAdClosed);
    return true;
  }

  void loadRewarded() {
    if (_rewardedLoading) return;
    if (_rewarded != null && _fresh(_rewardedLoadedAt, _rewardedTtl)) return;
    _rewarded?.dispose();
    _rewarded = null;
    _rewardedLoading = true;
    RewardedAd.load(
      adUnitId: AppConstants.admobRewardedId,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) {
          _rewarded = ad;
          _rewardedLoadedAt = DateTime.now();
          _rewardedLoading = false;
          _rewardedAttempts = 0;
        },
        onAdFailedToLoad: (_) {
          _rewarded = null;
          _rewardedLoading = false;
          if (_rewardedAttempts < _maxRetries) {
            final delay = _backoff(++_rewardedAttempts);
            Timer(delay, loadRewarded);
          }
        },
      ),
    );
  }

  /// Shows a rewarded ad if one is loaded. [onReward] fires only when the
  /// user actually earns the reward. [onAdClosed] fires once the ad is
  /// dismissed or fails to show, regardless of whether the reward was
  /// earned — use it to resume an action that should proceed either way.
  /// Returns false (no-op) if no ad is ready — callers should fall back to
  /// granting the action directly so ad inventory never blocks a core
  /// feature.
  bool showRewarded({
    required void Function() onReward,
    void Function()? onAdClosed,
  }) {
    if (_rewarded == null || !_fresh(_rewardedLoadedAt, _rewardedTtl)) {
      loadRewarded(); // refresh stale / missing ad for next time
      return false;
    }
    final ad = _rewarded!;
    _rewarded = null;
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (a) {
        a.dispose();
        loadRewarded();
        onAdClosed?.call();
      },
      onAdFailedToShowFullScreenContent: (a, _) {
        a.dispose();
        loadRewarded();
        onAdClosed?.call();
      },
    );
    ad.show(onUserEarnedReward: (_, __) => onReward());
    return true;
  }
}
