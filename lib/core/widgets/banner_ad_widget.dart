import 'dart:async';

import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import '../di/injection.dart';
import '../services/ad_service.dart';

/// Drop-in anchored adaptive banner. Loads its own [BannerAd], retries a few
/// times on failure, and disposes it on unmount.
class BannerAdWidget extends StatefulWidget {
  const BannerAdWidget({super.key});

  @override
  State<BannerAdWidget> createState() => _BannerAdWidgetState();
}

class _BannerAdWidgetState extends State<BannerAdWidget> {
  static const _maxRetries = 3;

  BannerAd? _ad;
  bool _loaded = false;
  bool _started = false;
  int _attempts = 0;
  Timer? _retryTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _load(MediaQuery.of(context).size.width.truncate());
  }

  Future<void> _load(int width) async {
    final ads = sl<AdService>();
    final size = await ads.adaptiveBannerSize(width);
    if (!mounted) return;
    _ad = ads.createBannerAd(
      size: size,
      onLoaded: () {
        if (mounted) setState(() => _loaded = true);
      },
      onFailed: () {
        _ad = null; // already disposed by AdService
        if (!mounted || _attempts >= _maxRetries) return;
        _attempts++;
        _retryTimer = Timer(Duration(seconds: 15 * _attempts), () {
          if (mounted) _load(width);
        });
      },
    );
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    _ad?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ad = _ad;
    if (!_loaded || ad == null) return const SizedBox.shrink();
    return SizedBox(
      width: ad.size.width.toDouble(),
      height: ad.size.height.toDouble(),
      child: AdWidget(ad: ad),
    );
  }
}
