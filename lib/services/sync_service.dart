import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/local/database.dart';

enum SyncStatus {
  idle,
  syncing,
  offline,
  unauthenticated,
  error,
}

class SyncState {
  const SyncState({
    required this.status,
    required this.isOnline,
    this.lastSyncedAt,
    this.lastError,
    this.lastErrorDetails,
    this.lastErrorAt,
    this.lastPushedCount = 0,
    this.lastPulledCount = 0,
  });

  final SyncStatus status;
  final bool isOnline;
  final DateTime? lastSyncedAt;

  /// رسالة الخطأ المختصرة والواضحة للمستخدم (تشمل رسالة Supabase الفعلية)
  final String? lastError;

  /// التفاصيل التقنية الكاملة للخطأ (المرحلة، الجدول، الكود، التفاصيل، التلميح)
  final String? lastErrorDetails;

  /// توقيت آخر خطأ مزامنة
  final DateTime? lastErrorAt;

  final int lastPushedCount;
  final int lastPulledCount;

  SyncState copyWith({
    SyncStatus? status,
    bool? isOnline,
    DateTime? lastSyncedAt,
    String? lastError,
    String? lastErrorDetails,
    DateTime? lastErrorAt,
    bool clearError = false,
    int? lastPushedCount,
    int? lastPulledCount,
  }) {
    return SyncState(
      status: status ?? this.status,
      isOnline: isOnline ?? this.isOnline,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      lastError: clearError ? null : (lastError ?? this.lastError),
      lastErrorDetails:
          clearError ? null : (lastErrorDetails ?? this.lastErrorDetails),
      lastErrorAt: clearError ? null : (lastErrorAt ?? this.lastErrorAt),
      lastPushedCount: lastPushedCount ?? this.lastPushedCount,
      lastPulledCount: lastPulledCount ?? this.lastPulledCount,
    );
  }
}

/// خدمة المزامنة الثنائية (Push & Pull) بين SQLite (Drift) وSupabase
/// تعمل تلقائياً عند توفر الاتصال بالإنترنت وعند تسجيل الدخول وبعد أي تعديل محلي،
/// وتحتفظ بسبب أي فشل فعلي من Supabase لعرضه بوضوح للمستخدم.
class SyncService extends ChangeNotifier {
  SyncService({
    required this.db,
    required this.supabase,
    Connectivity? connectivity,
    this.periodicInterval = const Duration(seconds: 60),
  }) : _connectivity = connectivity ?? Connectivity();

  final AppDatabase db;
  final SupabaseClient supabase;
  final Connectivity _connectivity;
  final Duration periodicInterval;

  static const _metaKeyCurrencies = 'last_pull_currencies';
  static const _metaKeyAccounts = 'last_pull_accounts';
  static const _metaKeyTransactions = 'last_pull_transactions';

  /// هامش أمان زمني لتجنب فقدان سجلات بسبب فرق التوقيت بين الأجهزة
  static const _clockSkewOverlap = Duration(seconds: 5);

  SyncState _state = const SyncState(
    status: SyncStatus.idle,
    isOnline: true,
  );
  SyncState get state => _state;

  String? get lastError => _state.lastError;
  String? get lastErrorDetails => _state.lastErrorDetails;

  final StreamController<SyncState> _stateController =
      StreamController<SyncState>.broadcast();
  final StreamController<String?> _errorController =
      StreamController<String?>.broadcast();

  Stream<SyncState> get stateStream => _stateController.stream;
  Stream<String?> get errorStream => _errorController.stream;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  StreamSubscription<AuthState>? _authSub;
  Timer? _periodicTimer;
  Timer? _debounceTimer;

  bool _started = false;
  bool _isSyncing = false;
  bool _pendingSync = false;

  /// تشغيل مراقبة الاتصال بالإنترنت والمصادقة والمزامنة الدورية
  Future<void> start() async {
    if (_started) return;
    _started = true;

    final initialResults = await _connectivity.checkConnectivity();
    final online = _hasNetwork(initialResults);
    _updateState(
      _state.copyWith(
        isOnline: online,
        status: online ? SyncStatus.idle : SyncStatus.offline,
      ),
    );

    _connectivitySub = _connectivity.onConnectivityChanged.listen((results) {
      final nowOnline = _hasNetwork(results);
      final wasOffline = !_state.isOnline;

      _updateState(
        _state.copyWith(
          isOnline: nowOnline,
          status: nowOnline
              ? (_isSyncing ? SyncStatus.syncing : SyncStatus.idle)
              : SyncStatus.offline,
          clearError: nowOnline,
        ),
      );

      if (nowOnline && wasOffline) {
        unawaited(syncNow());
      }
    });

    _authSub = supabase.auth.onAuthStateChange.listen((authState) {
      if (authState.session != null) {
        unawaited(syncNow(fullPull: true));
      } else {
        _updateState(_state.copyWith(status: SyncStatus.unauthenticated));
      }
    });

    _periodicTimer = Timer.periodic(periodicInterval, (_) {
      if (_state.isOnline && supabase.auth.currentSession != null) {
        unawaited(syncNow());
      }
    });

    if (online && supabase.auth.currentSession != null) {
      unawaited(syncNow());
    }
  }

  /// جدولة مزامنة سريعة بعد التعديل المحلي
  void scheduleSync({Duration delay = const Duration(seconds: 2)}) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(delay, () {
      if (_state.isOnline && supabase.auth.currentSession != null) {
        unawaited(syncNow());
      }
    });
  }

  /// تنفيذ دورة مزامنة ثنائية كاملة (Pull ثم Push بترتيب الاعتمادية)
  /// الترتيب: currencies -> accounts -> transactions لضمان سلامة المفاتيح الأجنبية.
  Future<bool> syncNow({bool fullPull = false}) async {
    if (_isSyncing) {
      _pendingSync = true;
      return false;
    }

    final connectivityResults = await _connectivity.checkConnectivity();
    final online = _hasNetwork(connectivityResults);
    if (!online) {
      _updateState(
        _state.copyWith(
          isOnline: false,
          status: SyncStatus.offline,
        ),
      );
      return false;
    }

    if (supabase.auth.currentSession == null) {
      _updateState(
        _state.copyWith(
          isOnline: true,
          status: SyncStatus.unauthenticated,
          lastError: 'يلزم تسجيل الدخول أولاً للمزامنة مع السحابة.',
          lastErrorDetails: 'supabase.auth.currentSession == null',
          lastErrorAt: DateTime.now(),
        ),
      );
      return false;
    }

    _isSyncing = true;
    _updateState(
      _state.copyWith(
        isOnline: true,
        status: SyncStatus.syncing,
        clearError: true,
      ),
    );

    int totalPulled = 0;
    int totalPushed = 0;
    String currentStage = 'تهيئة المزامنة';

    try {
      // 1. مزامنة العملات (currencies)
      currentStage = 'سحب العملات (currencies)';
      totalPulled += await _pullCurrencies(fullPull: fullPull);

      currentStage = 'رفع العملات (currencies)';
      totalPushed += await _pushCurrencies();

      // 2. مزامنة الحسابات (accounts)
      currentStage = 'سحب الحسابات (accounts)';
      totalPulled += await _pullAccounts(fullPull: fullPull);

      currentStage = 'رفع الحسابات (accounts)';
      totalPushed += await _pushAccounts();

      // 3. مزامنة العمليات (transactions)
      currentStage = 'سحب العمليات (transactions)';
      totalPulled += await _pullTransactions(fullPull: fullPull);

      currentStage = 'رفع العمليات (transactions)';
      totalPushed += await _pushTransactions();

      // التأكد من وجود العملة والحسابات الأساسية محلياً دائماً
      await db.ensureDefaultDataIfEmpty();

      _updateState(
        _state.copyWith(
          status: SyncStatus.idle,
          isOnline: true,
          lastSyncedAt: DateTime.now(),
          lastPulledCount: totalPulled,
          lastPushedCount: totalPushed,
          clearError: true,
        ),
      );
      return true;
    } catch (e, st) {
      debugPrint('SyncService error at [$currentStage]: $e\n$st');
      final (summary, details) = _describeError(e, stage: currentStage);
      _updateState(
        _state.copyWith(
          status: SyncStatus.error,
          lastError: summary,
          lastErrorDetails: details,
          lastErrorAt: DateTime.now(),
        ),
      );
      return false;
    } finally {
      _isSyncing = false;
      if (_pendingSync) {
        _pendingSync = false;
        unawaited(syncNow());
      }
    }
  }

  // --------------------------------------------------------------------------
  // Push: رفع التعديلات المحلية (is_synced = false) إلى Supabase
  // --------------------------------------------------------------------------

  Future<int> _pushCurrencies() async {
    final unsynced = await db.getUnsyncedCurrencies();
    if (unsynced.isEmpty) return 0;

    final payload = unsynced
        .map(
          (c) => <String, dynamic>{
            'code': c.code,
            'name': c.name,
            'symbol': c.symbol,
            'exchange_rate': c.exchangeRate,
            'is_base': c.isBase,
            'updated_at': c.updatedAt.toUtc().toIso8601String(),
          },
        )
        .toList();

    await supabase.from('currencies').upsert(payload, onConflict: 'code');
    await db.markCurrenciesSynced(unsynced.map((c) => c.code).toList());
    return unsynced.length;
  }

  Future<int> _pushAccounts() async {
    final unsynced = await db.getUnsyncedAccounts();
    if (unsynced.isEmpty) return 0;

    final payload = unsynced
        .map(
          (a) => <String, dynamic>{
            'id': a.id,
            'name': a.name,
            'account_type': a.accountType,
            'currency_code': a.currencyCode,
            'phone': a.phone,
            'credit_limit': a.creditLimit,
            'notes': a.notes,
            'is_active': a.isActive,
            'created_at': a.createdAt.toUtc().toIso8601String(),
            'updated_at': a.updatedAt.toUtc().toIso8601String(),
            'deleted_at': a.deletedAt?.toUtc().toIso8601String(),
          },
        )
        .toList();

    await supabase.from('accounts').upsert(payload, onConflict: 'id');
    await db.markAccountsSynced(unsynced.map((a) => a.id).toList());
    return unsynced.length;
  }

  Future<int> _pushTransactions() async {
    final unsynced = await db.getUnsyncedTransactions();
    if (unsynced.isEmpty) return 0;

    final payload = unsynced
        .map(
          (t) => <String, dynamic>{
            'id': t.id,
            'tx_type': t.txType,
            'debit_account_id': t.debitAccountId,
            'credit_account_id': t.creditAccountId,
            'amount': t.amount,
            'currency_code': t.currencyCode,
            'exchange_rate': t.exchangeRate,
            'tx_date': t.txDate.toUtc().toIso8601String(),
            'description': t.description,
            'reference_no': t.referenceNo,
            'created_at': t.createdAt.toUtc().toIso8601String(),
            'updated_at': t.updatedAt.toUtc().toIso8601String(),
            'deleted_at': t.deletedAt?.toUtc().toIso8601String(),
          },
        )
        .toList();

    await supabase.from('transactions').upsert(payload, onConflict: 'id');
    await db.markTransactionsSynced(unsynced.map((t) => t.id).toList());
    return unsynced.length;
  }

  // --------------------------------------------------------------------------
  // Pull: سحب التحديثات السحابية من Supabase ودمجها محلياً
  // --------------------------------------------------------------------------

  Future<int> _pullCurrencies({required bool fullPull}) async {
    final lastPull =
        fullPull ? null : await db.getSyncMetaTimestamp(_metaKeyCurrencies);
    final pullStartedAt = DateTime.now().toUtc();

    var query = supabase.from('currencies').select();
    if (lastPull != null) {
      final since = lastPull.subtract(_clockSkewOverlap).toIso8601String();
      query = query.gte('updated_at', since);
    }

    final List<dynamic> rows = await query.order('updated_at', ascending: true);
    if (rows.isEmpty) {
      await db.setSyncMetaTimestamp(_metaKeyCurrencies, pullStartedAt);
      return 0;
    }

    DateTime latestSeen = pullStartedAt;
    final companions = <CurrenciesCompanion>[];

    for (final raw in rows) {
      final map = Map<String, dynamic>.from(raw as Map);
      final updatedAt = _parseDateTime(map['updated_at']) ?? pullStartedAt;
      if (updatedAt.isAfter(latestSeen)) latestSeen = updatedAt;

      companions.add(
        CurrenciesCompanion(
          code: Value(map['code'] as String),
          name: Value(map['name'] as String),
          symbol: Value((map['symbol'] as String?) ?? ''),
          exchangeRate: Value(_parseDouble(map['exchange_rate'], fallback: 1.0)),
          isBase: Value((map['is_base'] as bool?) ?? false),
          updatedAt: Value(updatedAt),
          isSynced: const Value(true),
        ),
      );
    }

    final applied = await db.upsertCurrenciesFromRemote(companions);
    await db.setSyncMetaTimestamp(_metaKeyCurrencies, latestSeen);
    return applied;
  }

  Future<int> _pullAccounts({required bool fullPull}) async {
    final lastPull =
        fullPull ? null : await db.getSyncMetaTimestamp(_metaKeyAccounts);
    final pullStartedAt = DateTime.now().toUtc();

    var query = supabase.from('accounts').select();
    if (lastPull != null) {
      final since = lastPull.subtract(_clockSkewOverlap).toIso8601String();
      query = query.gte('updated_at', since);
    }

    final List<dynamic> rows = await query.order('updated_at', ascending: true);
    if (rows.isEmpty) {
      await db.setSyncMetaTimestamp(_metaKeyAccounts, pullStartedAt);
      return 0;
    }

    DateTime latestSeen = pullStartedAt;
    final companions = <AccountsCompanion>[];

    for (final raw in rows) {
      final map = Map<String, dynamic>.from(raw as Map);
      final createdAt = _parseDateTime(map['created_at']) ?? pullStartedAt;
      final updatedAt = _parseDateTime(map['updated_at']) ?? createdAt;
      if (updatedAt.isAfter(latestSeen)) latestSeen = updatedAt;

      companions.add(
        AccountsCompanion(
          id: Value(map['id'] as String),
          name: Value(map['name'] as String),
          accountType: Value(map['account_type'] as String),
          currencyCode: Value(map['currency_code'] as String),
          phone: Value(map['phone'] as String?),
          creditLimit: Value(_parseDouble(map['credit_limit'], fallback: 0.0)),
          notes: Value(map['notes'] as String?),
          isActive: Value((map['is_active'] as bool?) ?? true),
          createdAt: Value(createdAt),
          updatedAt: Value(updatedAt),
          deletedAt: Value(_parseDateTime(map['deleted_at'])),
          isSynced: const Value(true),
        ),
      );
    }

    final applied = await db.upsertAccountsFromRemote(companions);
    await db.setSyncMetaTimestamp(_metaKeyAccounts, latestSeen);
    return applied;
  }

  Future<int> _pullTransactions({required bool fullPull}) async {
    final lastPull =
        fullPull ? null : await db.getSyncMetaTimestamp(_metaKeyTransactions);
    final pullStartedAt = DateTime.now().toUtc();

    var query = supabase.from('transactions').select();
    if (lastPull != null) {
      final since = lastPull.subtract(_clockSkewOverlap).toIso8601String();
      query = query.gte('updated_at', since);
    }

    final List<dynamic> rows = await query.order('updated_at', ascending: true);
    if (rows.isEmpty) {
      await db.setSyncMetaTimestamp(_metaKeyTransactions, pullStartedAt);
      return 0;
    }

    DateTime latestSeen = pullStartedAt;
    final companions = <TransactionsCompanion>[];

    for (final raw in rows) {
      final map = Map<String, dynamic>.from(raw as Map);
      final createdAt = _parseDateTime(map['created_at']) ?? pullStartedAt;
      final updatedAt = _parseDateTime(map['updated_at']) ?? createdAt;
      final txDate = _parseDateTime(map['tx_date']) ?? createdAt;
      if (updatedAt.isAfter(latestSeen)) latestSeen = updatedAt;

      companions.add(
        TransactionsCompanion(
          id: Value(map['id'] as String),
          txType: Value(map['tx_type'] as String),
          debitAccountId: Value(map['debit_account_id'] as String),
          creditAccountId: Value(map['credit_account_id'] as String),
          amount: Value(_parseDouble(map['amount'], fallback: 0.0)),
          currencyCode: Value(map['currency_code'] as String),
          exchangeRate: Value(_parseDouble(map['exchange_rate'], fallback: 1.0)),
          txDate: Value(txDate),
          description: Value(map['description'] as String?),
          referenceNo: Value(map['reference_no'] as String?),
          createdAt: Value(createdAt),
          updatedAt: Value(updatedAt),
          deletedAt: Value(_parseDateTime(map['deleted_at'])),
          isSynced: const Value(true),
        ),
      );
    }

    final applied = await db.upsertTransactionsFromRemote(companions);
    await db.setSyncMetaTimestamp(_metaKeyTransactions, latestSeen);
    return applied;
  }

  // --------------------------------------------------------------------------
  // أدوات مساعدة وتشخيص الأخطاء
  // --------------------------------------------------------------------------

  bool _hasNetwork(List<ConnectivityResult> results) {
    return results.any((r) => r != ConnectivityResult.none);
  }

  DateTime? _parseDateTime(dynamic value) {
    if (value == null) return null;
    if (value is DateTime) return value.toUtc();
    if (value is String && value.isNotEmpty) {
      return DateTime.tryParse(value)?.toUtc();
    }
    return null;
  }

  double _parseDouble(dynamic value, {required double fallback}) {
    if (value == null) return fallback;
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? fallback;
    return fallback;
  }

  (String summary, String details) _describeError(
    Object e, {
    required String stage,
  }) {
    if (e is PostgrestException) {
      final parts = <String>[
        'المرحلة: $stage',
        'الرسالة: ${e.message}',
        if (e.code != null && e.code!.isNotEmpty) 'الكود: ${e.code}',
        if (e.details != null && '${e.details}'.isNotEmpty)
          'التفاصيل: ${e.details}',
        if (e.hint != null && e.hint!.isNotEmpty) 'التلميح: ${e.hint}',
      ];

      String friendlyHint = '';
      if (e.code == '42501') {
        friendlyHint = ' (صلاحيات RLS تمنع هذه العملية في Supabase)';
      } else if (e.code == '23503') {
        friendlyHint = ' (ارتباط غير موجود بين الجداول في Supabase)';
      } else if (e.code == '42703' || e.code == 'PGRST204') {
        friendlyHint = ' (عدم تطابق اسم عمود مع جدول Supabase)';
      } else if (e.code == '42P01' || e.code == 'PGRST205') {
        friendlyHint = ' (الجدول غير موجود في Supabase)';
      }

      final summary = 'فشل أثناء $stage$friendlyHint: ${e.message}';
      return (summary, parts.join('\n'));
    }

    if (e is AuthException) {
      final summary = 'مشكلة في جلسة الدخول أثناء $stage: ${e.message}';
      final details = 'المرحلة: $stage\nAuthException (${e.statusCode ?? '-'}): ${e.message}';
      return (summary, details);
    }

    if (e is SocketException) {
      const summary = 'تعذر الوصول إلى خادم السحابة. تحقق من اتصال الإنترنت.';
      final details = 'المرحلة: $stage\nSocketException: ${e.message}';
      return (summary, details);
    }

    final summary = 'خطأ أثناء $stage: $e';
    final details = 'المرحلة: $stage\nالنوع: ${e.runtimeType}\nالخطأ: $e';
    return (summary, details);
  }

  void _updateState(SyncState next) {
    final prevError = _state.lastError;
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(next);
    }
    if (prevError != next.lastError && !_errorController.isClosed) {
      _errorController.add(next.lastError);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    _authSub?.cancel();
    _periodicTimer?.cancel();
    _debounceTimer?.cancel();
    _stateController.close();
    _errorController.close();
    super.dispose();
  }
}
