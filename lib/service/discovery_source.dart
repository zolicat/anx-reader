part of 'shop_sources.dart';

/// Native reads and downloads can only use this plugin's own profile.
/// A challenge stops subsequent background requests until an explicit visit.
class DiscoverySource extends AccountSource {
  final _FeedAccess _access;
  factory DiscoverySource(SourceSession? session,
          {required bool Function() chinese}) =>
      DiscoverySource._(_FeedAccess(), session, chinese);

  DiscoverySource._(
      this._access, SourceSession? session, bool Function() chinese)
      : super(SourceExtensions.forHost(SourceExtensions.discovery!.host),
            session, _access.run,
            chinese: chinese);

  bool get verificationRequired => _access.verify;
  SourceAccessPaused? get restriction =>
      _access.local.restriction(DateTime.now());
  SourceAccounts get accounts => _access.accounts;
  Future<void> saveWait(SourceAccessPaused? value) =>
      _access.local.saveRestriction(value);

  void reset() {
    _access.verify = false;
    _searches.clear();
    _details.clear();
  }

  @override
  bool get hasHome => true;
}

class _FeedAccess {
  final accounts =
      SourceAccounts(Prefs().prefs, SourceExtensions.discovery!.host);
  final local =
      SourceLocalState(Prefs().prefs, SourceExtensions.discovery!.host);
  bool verify = false;

  Future<T> run<T>(Future<T> Function(String? profile) operation) async {
    final pause = local.restriction(DateTime.now());
    if (pause != null) throw pause;
    if (verify) throw const RecommendationLoginRequired();
    final current = accounts.profiles.firstOrNull;
    try {
      return await operation(current?.saved == true ? current!.id : null);
    } on RecommendationLoginRequired {
      verify = true;
      rethrow;
    } on SourceAccessPaused catch (error) {
      await local.saveRestriction(error);
      rethrow;
    }
  }
}
