import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'data/local/database.dart';
import 'services/sync_service.dart';
import 'ui/owner_dialogs.dart';

const String _supabaseUrl = 'https://hlsifakiswxttpjwvzsb.supabase.co';
const String _supabasePublishableKey =
    'sb_publishable_ZJuXSy5Ez8YgfWwILsLdaQ_aE8ds0Qk';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Supabase.initialize(
    url: _supabaseUrl,
    publishableKey: _supabasePublishableKey,
  );

  final database = AppDatabase();

  // تهيئة محلية فورية للعملة الأساسية والحسابات الأساسية (الدرج، البنك، المبيعات، المشتريات، المصاريف)
  // ليعمل التطبيق فوراً بدون انتظار السحابة أو الإنترنت.
  await database.ensureDefaultDataIfEmpty();

  final syncService = SyncService(
    db: database,
    supabase: Supabase.instance.client,
  );

  await syncService.start();

  runApp(
    UfuqGroceryApp(
      db: database,
      syncService: syncService,
    ),
  );
}

class UfuqGroceryApp extends StatelessWidget {
  const UfuqGroceryApp({
    super.key,
    required this.db,
    required this.syncService,
  });

  final AppDatabase db;
  final SyncService syncService;

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF0F766E),
      brightness: Brightness.light,
    );

    return MaterialApp(
      title: 'أفق — حساب البقالة',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [
        Locale('ar'),
        Locale('en'),
      ],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      builder: (context, child) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: child ?? const SizedBox.shrink(),
        );
      },
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: colorScheme,
        scaffoldBackgroundColor: const Color(0xFFF4F7F6),
        cardTheme: CardThemeData(
          elevation: 0,
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: Colors.grey.shade200),
          ),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.grey.shade50,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 14,
          ),
        ),
        appBarTheme: AppBarTheme(
          backgroundColor: Colors.white,
          foregroundColor: colorScheme.onSurface,
          elevation: 0,
          scrolledUnderElevation: 1,
          centerTitle: false,
        ),
      ),
      home: AuthGate(
        db: db,
        syncService: syncService,
      ),
    );
  }
}

/// بوابة المصادقة
class AuthGate extends StatelessWidget {
  const AuthGate({
    super.key,
    required this.db,
    required this.syncService,
  });

  final AppDatabase db;
  final SyncService syncService;

  @override
  Widget build(BuildContext context) {
    final auth = Supabase.instance.client.auth;

    return StreamBuilder<AuthState>(
      stream: auth.onAuthStateChange,
      builder: (context, snapshot) {
        final session = snapshot.data?.session ?? auth.currentSession;
        if (session == null) {
          return OwnerLoginScreen(
            db: db,
            syncService: syncService,
          );
        }
        return DashboardShell(
          db: db,
          syncService: syncService,
          userEmail: session.user.email ?? 'صاحب البقالة',
        );
      },
    );
  }
}

// ============================================================================
// شاشة تسجيل دخول صاحب البقالة
// ============================================================================

class OwnerLoginScreen extends StatefulWidget {
  const OwnerLoginScreen({
    super.key,
    required this.db,
    required this.syncService,
  });

  final AppDatabase db;
  final SyncService syncService;

  @override
  State<OwnerLoginScreen> createState() => _OwnerLoginScreenState();
}

class _OwnerLoginScreenState extends State<OwnerLoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _isLoading = false;
  bool _obscurePassword = true;
  String? _errorMessage;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _signIn() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      await Supabase.instance.client.auth.signInWithPassword(
        email: _emailController.text.trim(),
        password: _passwordController.text,
      );
      unawaited(widget.syncService.syncNow(fullPull: true));
    } on AuthException catch (e) {
      setState(() {
        _errorMessage = _translateAuthError(e.message);
      });
    } catch (_) {
      setState(() {
        _errorMessage =
            'تعذر الاتصال بالإنترنت لتسجيل الدخول. تحقق من الشبكة وحاول مجدداً.';
      });
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  String _translateAuthError(String raw) {
    final lower = raw.toLowerCase();
    if (lower.contains('invalid login credentials')) {
      return 'البريد الإلكتروني أو كلمة المرور غير صحيحة.';
    }
    if (lower.contains('email not confirmed')) {
      return 'يرجى تأكيد البريد الإلكتروني أولاً.';
    }
    if (lower.contains('network') || lower.contains('socket')) {
      return 'لا يوجد اتصال بالإنترنت لتسجيل الدخول الأولي.';
    }
    return 'فشل تسجيل الدخول: $raw';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isWide = MediaQuery.sizeOf(context).width >= 820;

    final loginCard = Card(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(
                      Icons.storefront_rounded,
                      color: theme.colorScheme.primary,
                      size: 30,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'حساب بقالتي',
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          'دفتر يومي بسيط للدرج والزبائن والموردين',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: Colors.grey.shade600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 28),
              TextFormField(
                controller: _emailController,
                keyboardType: TextInputType.emailAddress,
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.left,
                autofillHints: const [AutofillHints.email],
                decoration: const InputDecoration(
                  labelText: 'البريد الإلكتروني',
                  hintText: 'owner@store.com',
                  prefixIcon: Icon(Icons.email_outlined),
                ),
                validator: (value) {
                  final v = value?.trim() ?? '';
                  if (v.isEmpty || !v.contains('@')) {
                    return 'يرجى إدخال بريد إلكتروني صحيح';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _passwordController,
                obscureText: _obscurePassword,
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.left,
                autofillHints: const [AutofillHints.password],
                onFieldSubmitted: (_) => _signIn(),
                decoration: InputDecoration(
                  labelText: 'كلمة المرور',
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () {
                      setState(() => _obscurePassword = !_obscurePassword);
                    },
                  ),
                ),
                validator: (value) {
                  if (value == null || value.length < 6) {
                    return 'كلمة المرور يجب أن تكون 6 أحرف على الأقل';
                  }
                  return null;
                },
              ),
              if (_errorMessage != null) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.red.shade50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.red.shade200),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.error_outline, color: Colors.red.shade700),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _errorMessage!,
                          style: TextStyle(color: Colors.red.shade800),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: _isLoading ? null : _signIn,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                icon: _isLoading
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.login_rounded),
                label: Text(
                  _isLoading ? 'جاري الدخول...' : 'دخول إلى دفتر البقالة',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.offline_bolt_outlined,
                    size: 16,
                    color: Colors.grey.shade600,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      'يحفظ كل شيء محلياً حتى بدون إنترنت ويزامن تلقائياً بين جوالك واللابتوب',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: Colors.grey.shade600,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: isWide ? 900 : 440),
              child: isWide
                  ? Row(
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'حساب بقالتك بكل بساطة\nبدون أي تعقيد',
                                  style:
                                      theme.textTheme.headlineMedium?.copyWith(
                                    fontWeight: FontWeight.bold,
                                    height: 1.35,
                                  ),
                                ),
                                const SizedBox(height: 18),
                                const _FeatureBullet(
                                  icon: Icons.point_of_sale_rounded,
                                  text: 'اعرف كم في الدرج والبنك لحظة بلحظة',
                                ),
                                const SizedBox(height: 10),
                                const _FeatureBullet(
                                  icon: Icons.people_outline_rounded,
                                  text: 'تابع ديون الزبائن ومستحقات الموردين بضغطة زر',
                                ),
                                const SizedBox(height: 10),
                                const _FeatureBullet(
                                  icon: Icons.sync_rounded,
                                  text: 'يعمل بدون إنترنت ويحفظ نسخة تلقائية بين اللابتوب والهاتف',
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 24),
                        SizedBox(width: 420, child: loginCard),
                      ],
                    )
                  : loginCard,
            ),
          ),
        ),
      ),
    );
  }
}

class _FeatureBullet extends StatelessWidget {
  const _FeatureBullet({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 22, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: Colors.grey.shade800,
                ),
          ),
        ),
      ],
    );
  }
}

// ============================================================================
// الواجهة الرئيسية المتجاوبة (لابتوب وهاتف - RTL - لغة يومية مبسطة)
// ============================================================================

class DashboardShell extends StatefulWidget {
  const DashboardShell({
    super.key,
    required this.db,
    required this.syncService,
    required this.userEmail,
  });

  final AppDatabase db;
  final SyncService syncService;
  final String userEmail;

  @override
  State<DashboardShell> createState() => _DashboardShellState();
}

class _DashboardShellState extends State<DashboardShell> {
  int _selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    unawaited(widget.db.ensureDefaultDataIfEmpty());
    unawaited(widget.syncService.syncNow());
  }

  void _onSavedSuccess(String message) {
    widget.syncService.scheduleSync();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _openDailyCashSale() async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => DailyCashSaleDialog(db: widget.db),
    );
    if (saved == true) _onSavedSuccess('تمت إضافة الدخل إلى الدرج بنجاح.');
  }

  Future<void> _openRecordCustomerDebt({String? customerId}) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => RecordCustomerDebtDialog(
        db: widget.db,
        initialCustomerId: customerId,
      ),
    );
    if (saved == true) _onSavedSuccess('تم تسجيل الدين على الزبون بنجاح.');
  }

  Future<void> _openReceiveFromCustomer({String? customerId}) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => ReceiveFromCustomerDialog(
        db: widget.db,
        initialCustomerId: customerId,
      ),
    );
    if (saved == true) _onSavedSuccess('تم تسجيل استلام المبلغ بنجاح.');
  }

  Future<void> _openBuyGoods({
    bool initialOnCredit = false,
    String? supplierId,
  }) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => BuyGoodsDialog(
        db: widget.db,
        initialOnCredit: initialOnCredit,
        initialSupplierId: supplierId,
      ),
    );
    if (saved == true) _onSavedSuccess('تم تسجيل شراء البضاعة بنجاح.');
  }

  Future<void> _openPaySupplier(AccountBalance supplierBalance) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => PaySupplierDialog(
        db: widget.db,
        supplierBalance: supplierBalance,
      ),
    );
    if (saved == true) _onSavedSuccess('تم تسجيل السداد للمورد بنجاح.');
  }

  Future<void> _openRecordExpense() async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => RecordExpenseDialog(db: widget.db),
    );
    if (saved == true) _onSavedSuccess('تم تسجيل المصروف بنجاح.');
  }

  Future<void> _openQuickAddPerson(String accountType) async {
    final id = await showDialog<String>(
      context: context,
      builder: (_) => QuickPersonDialog(
        db: widget.db,
        accountType: accountType,
      ),
    );
    if (id != null) {
      _onSavedSuccess(
        accountType == AccountTypes.customer
            ? 'تمت إضافة الزبون بنجاح.'
            : 'تمت إضافة المورد بنجاح.',
      );
    }
  }

  void _openSyncDialog() {
    showDialog<void>(
      context: context,
      builder: (_) => SyncStatusDialog(
        db: widget.db,
        syncService: widget.syncService,
        userEmail: widget.userEmail,
        onSignOut: _signOut,
      ),
    );
  }

  Future<void> _signOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('تسجيل الخروج'),
        content: const Text(
          'هل تريد تسجيل الخروج من هذا الجهاز؟ ستبقى بياناتك محفوظة بأمان.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('تسجيل الخروج'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await Supabase.instance.client.auth.signOut();
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final isDesktop = width >= 900;
    final isExtendedRail = width >= 1180;

    final pages = [
      _HomeTab(
        db: widget.db,
        syncService: widget.syncService,
        onDailyCashSale: _openDailyCashSale,
        onCustomerDebt: () => _openRecordCustomerDebt(),
        onReceiveFromCustomer: () => _openReceiveFromCustomer(),
        onBuyGoods: () => _openBuyGoods(),
        onRecordExpense: _openRecordExpense,
        onShowSyncDetails: _openSyncDialog,
      ),
      _PeopleTab(
        db: widget.db,
        accountType: AccountTypes.customer,
        onAddPerson: () => _openQuickAddPerson(AccountTypes.customer),
        onPrimaryAction: (entry) =>
            _openRecordCustomerDebt(customerId: entry.account.id),
        onSecondaryAction: (entry) =>
            _openReceiveFromCustomer(customerId: entry.account.id),
      ),
      _PeopleTab(
        db: widget.db,
        accountType: AccountTypes.supplier,
        onAddPerson: () => _openQuickAddPerson(AccountTypes.supplier),
        onPrimaryAction: (entry) => _openBuyGoods(
          initialOnCredit: true,
          supplierId: entry.account.id,
        ),
        onSecondaryAction: _openPaySupplier,
      ),
      _DailyLogTab(
        db: widget.db,
        syncService: widget.syncService,
      ),
    ];

    const destinations = [
      (Icons.home_outlined, Icons.home_rounded, 'الرئيسية'),
      (Icons.people_outline, Icons.people_rounded, 'الزبائن'),
      (Icons.local_shipping_outlined, Icons.local_shipping_rounded, 'الموردون'),
      (Icons.history_outlined, Icons.history_rounded, 'السجل اليومي'),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Icon(
              Icons.storefront_rounded,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 10),
            const Flexible(
              child: Text(
                'حساب بقالتي',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        actions: [
          _SyncStatusChip(
            db: widget.db,
            syncService: widget.syncService,
            onTap: _openSyncDialog,
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Column(
        children: [
          // شريط تنبيه فوري عند وجود خطأ مزامنة يعرض السبب الحقيقي عند الضغط عليه
          ListenableBuilder(
            listenable: widget.syncService,
            builder: (context, _) {
              final state = widget.syncService.state;
              if (state.status != SyncStatus.error || state.lastError == null) {
                return const SizedBox.shrink();
              }
              return Material(
                color: Colors.red.shade50,
                child: InkWell(
                  onTap: _openSyncDialog,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(color: Colors.red.shade200),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.sync_problem_rounded,
                          color: Colors.red.shade700,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            state.lastError!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.red.shade900,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'عرض التفاصيل',
                          style: TextStyle(
                            color: Colors.red.shade800,
                            fontWeight: FontWeight.bold,
                            decoration: TextDecoration.underline,
                            fontSize: 12.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
          Expanded(
            child: Row(
              children: [
                if (isDesktop) ...[
                  NavigationRail(
                    selectedIndex: _selectedIndex,
                    extended: isExtendedRail,
                    backgroundColor: Colors.white,
                    onDestinationSelected: (index) {
                      setState(() => _selectedIndex = index);
                    },
                    trailing: Expanded(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: IconButton(
                            tooltip: 'حالة المزامنة والحساب',
                            onPressed: _openSyncDialog,
                            icon: const Icon(Icons.settings_outlined),
                          ),
                        ),
                      ),
                    ),
                    destinations: destinations
                        .map(
                          (d) => NavigationRailDestination(
                            icon: Icon(d.$1),
                            selectedIcon: Icon(d.$2),
                            label: Text(d.$3),
                          ),
                        )
                        .toList(),
                  ),
                  const VerticalDivider(width: 1),
                ],
                Expanded(
                  child: IndexedStack(
                    index: _selectedIndex,
                    children: pages,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: isDesktop
          ? null
          : NavigationBar(
              selectedIndex: _selectedIndex,
              onDestinationSelected: (index) {
                setState(() => _selectedIndex = index);
              },
              destinations: destinations
                  .map(
                    (d) => NavigationDestination(
                      icon: Icon(d.$1),
                      selectedIcon: Icon(d.$2),
                      label: d.$3,
                    ),
                  )
                  .toList(),
            ),
    );
  }
}

// ============================================================================
// شارة حالة المزامنة الحية (الضغط عليها يفتح التفاصيل وسبب أي خطأ)
// ============================================================================

class _SyncStatusChip extends StatelessWidget {
  const _SyncStatusChip({
    required this.db,
    required this.syncService,
    required this.onTap,
  });

  final AppDatabase db;
  final SyncService syncService;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: syncService,
      builder: (context, _) {
        final state = syncService.state;
        return StreamBuilder<int>(
          stream: db.watchPendingSyncCount(),
          builder: (context, pendingSnap) {
            final pending = pendingSnap.data ?? 0;

            final (Color color, IconData icon, String label) =
                switch (state.status) {
              SyncStatus.syncing => (
                  Colors.blue.shade700,
                  Icons.sync_rounded,
                  'جاري المزامنة...'
                ),
              SyncStatus.offline => (
                  Colors.orange.shade800,
                  Icons.cloud_off_rounded,
                  pending > 0 ? 'بدون نت ($pending محفوظ)' : 'بدون نت'
                ),
              SyncStatus.error => (
                  Colors.red.shade700,
                  Icons.sync_problem_rounded,
                  'تعذرت المزامنة'
                ),
              SyncStatus.unauthenticated => (
                  Colors.grey.shade700,
                  Icons.lock_outline,
                  'غير مسجّل'
                ),
              SyncStatus.idle => (
                  pending > 0 ? Colors.amber.shade800 : Colors.teal.shade700,
                  pending > 0
                      ? Icons.cloud_upload_outlined
                      : Icons.cloud_done_rounded,
                  pending > 0 ? '$pending بانتظار الرفع' : 'متزامن'
                ),
            };

            return InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: onTap,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: color.withValues(alpha: 0.35)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (state.status == SyncStatus.syncing)
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: color,
                        ),
                      )
                    else
                      Icon(icon, size: 16, color: color),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: TextStyle(
                        color: color,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

// ============================================================================
// التبويب 1: الرئيسية (البطاقات الـ 6 + الأزرار الكبيرة الـ 5 + آخر الحركات)
// ============================================================================

class _HomeTab extends StatelessWidget {
  const _HomeTab({
    required this.db,
    required this.syncService,
    required this.onDailyCashSale,
    required this.onCustomerDebt,
    required this.onReceiveFromCustomer,
    required this.onBuyGoods,
    required this.onRecordExpense,
    required this.onShowSyncDetails,
  });

  final AppDatabase db;
  final SyncService syncService;
  final VoidCallback onDailyCashSale;
  final VoidCallback onCustomerDebt;
  final VoidCallback onReceiveFromCustomer;
  final VoidCallback onBuyGoods;
  final VoidCallback onRecordExpense;
  final VoidCallback onShowSyncDetails;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<DashboardSummary>(
      stream: db.watchDashboardSummary(),
      builder: (context, snapshot) {
        final summary = snapshot.data ??
            const DashboardSummary(
              baseCurrencyCode: 'SAR',
              baseCurrencySymbol: 'ر.س',
              cashTotal: 0,
              bankTotal: 0,
              customersReceivable: 0,
              suppliersPayable: 0,
              todaySales: 0,
              todayPurchases: 0,
              todayExpenses: 0,
              monthSales: 0,
              monthExpenses: 0,
              pendingSyncCount: 0,
            );

        return RefreshIndicator(
          onRefresh: () => syncService.syncNow(),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final kpiCols = width >= 1050
                  ? 3
                  : width >= 650
                      ? 3
                      : 2;

              return ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  // 6 بطاقات واضحة ومباشرة بلغة صاحب البقالة
                  GridView.count(
                    crossAxisCount: kpiCols,
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: width >= 650 ? 2.0 : 1.48,
                    children: [
                      _SummaryCard(
                        title: 'الفلوس في الدرج',
                        value: formatMoney(
                          summary.cashTotal,
                          summary.baseCurrencySymbol,
                        ),
                        icon: Icons.point_of_sale_rounded,
                        color: const Color(0xFF0F766E),
                      ),
                      _SummaryCard(
                        title: 'البنك / التحويلات',
                        value: formatMoney(
                          summary.bankTotal,
                          summary.baseCurrencySymbol,
                        ),
                        icon: Icons.account_balance_rounded,
                        color: const Color(0xFF1D4ED8),
                      ),
                      _SummaryCard(
                        title: 'ديون الزبائن (لك)',
                        value: formatMoney(
                          summary.customersReceivable,
                          summary.baseCurrencySymbol,
                        ),
                        icon: Icons.people_alt_rounded,
                        color: const Color(0xFFD97706),
                      ),
                      _SummaryCard(
                        title: 'ديون الموردين (عليك)',
                        value: formatMoney(
                          summary.suppliersPayable,
                          summary.baseCurrencySymbol,
                        ),
                        icon: Icons.local_shipping_rounded,
                        color: const Color(0xFFDC2626),
                      ),
                      _SummaryCard(
                        title: 'دخل اليوم',
                        value: formatMoney(
                          summary.todaySales,
                          summary.baseCurrencySymbol,
                        ),
                        icon: Icons.trending_up_rounded,
                        color: const Color(0xFF15803D),
                      ),
                      _SummaryCard(
                        title: 'مصاريف اليوم',
                        value: formatMoney(
                          summary.todayExpenses,
                          summary.baseCurrencySymbol,
                        ),
                        icon: Icons.receipt_long_rounded,
                        color: const Color(0xFF9333EA),
                      ),
                    ],
                  ),
                  const SizedBox(height: 22),

                  // 5 أزرار كبيرة وواضحة للعمليات اليومية
                  Text(
                    'ماذا تريد أن تسجل الآن؟',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                  ),
                  const SizedBox(height: 12),
                  _BigActionsGrid(
                    maxWidth: width,
                    onDailyCashSale: onDailyCashSale,
                    onCustomerDebt: onCustomerDebt,
                    onReceiveFromCustomer: onReceiveFromCustomer,
                    onBuyGoods: onBuyGoods,
                    onRecordExpense: onRecordExpense,
                  ),
                  const SizedBox(height: 22),

                  // آخر الحركات اليومية بلغة بسيطة
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'آخر الحركات',
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 10),
                          StreamBuilder<List<TransactionWithAccounts>>(
                            stream: db.watchRecentTransactions(limit: 6),
                            builder: (context, txSnap) {
                              final items = txSnap.data ?? const [];
                              if (items.isEmpty) {
                                return Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 24),
                                  child: Center(
                                    child: Text(
                                      'لا توجد حركات مسجلة بعد. اضغط على "دخل اليوم (كاش)" للبدء.',
                                      style: TextStyle(
                                        color: Colors.grey.shade600,
                                      ),
                                    ),
                                  ),
                                );
                              }
                              return ListView.separated(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                itemCount: items.length,
                                separatorBuilder: (_, _) =>
                                    const Divider(height: 1),
                                itemBuilder: (context, index) {
                                  return _MovementTile(item: items[index]);
                                },
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
              );
            },
          ),
        );
      },
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
  });

  final String title;
  final String value;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, color: color, size: 20),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Colors.grey.shade800,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
              ],
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                value,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BigActionsGrid extends StatelessWidget {
  const _BigActionsGrid({
    required this.maxWidth,
    required this.onDailyCashSale,
    required this.onCustomerDebt,
    required this.onReceiveFromCustomer,
    required this.onBuyGoods,
    required this.onRecordExpense,
  });

  final double maxWidth;
  final VoidCallback onDailyCashSale;
  final VoidCallback onCustomerDebt;
  final VoidCallback onReceiveFromCustomer;
  final VoidCallback onBuyGoods;
  final VoidCallback onRecordExpense;

  @override
  Widget build(BuildContext context) {
    final actions = [
      (
        'دخل اليوم (كاش)',
        'إضافة مبيعات الكاش للدرج',
        Icons.point_of_sale_rounded,
        const Color(0xFF0F766E),
        onDailyCashSale,
      ),
      (
        'سجّل دين على زبون',
        'بيع بالدين وإضافة زبون',
        Icons.post_add_rounded,
        const Color(0xFFD97706),
        onCustomerDebt,
      ),
      (
        'استلمت من زبون',
        'تسديد دين للدرج أو البنك',
        Icons.payments_rounded,
        const Color(0xFF15803D),
        onReceiveFromCustomer,
      ),
      (
        'اشتريت بضاعة',
        'كاش من الدرج أو دين لمورد',
        Icons.shopping_bag_rounded,
        const Color(0xFF1D4ED8),
        onBuyGoods,
      ),
      (
        'صرفت مصروف',
        'كهرباء، إيجار، أكياس، نقل',
        Icons.receipt_long_rounded,
        const Color(0xFF9333EA),
        onRecordExpense,
      ),
    ];

    final isWide = maxWidth >= 900;
    final itemWidth = isWide
        ? (maxWidth - 32 - 24) / 3
        : (maxWidth >= 560 ? (maxWidth - 32 - 12) / 2 : double.infinity);

    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: actions.map((a) {
        return SizedBox(
          width: itemWidth,
          child: Material(
            color: a.$4,
            borderRadius: BorderRadius.circular(16),
            elevation: 0,
            child: InkWell(
              onTap: a.$5,
              borderRadius: BorderRadius.circular(16),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 16,
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(a.$3, color: Colors.white, size: 26),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            a.$1,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 15.5,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            a.$2,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.9),
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      Icons.chevron_left_rounded,
                      color: Colors.white,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}

// ============================================================================
// التبويب 2 و 3: الزبائن والموردون (بطاقة لكل شخص بزرين مباشرين + كشف حركة)
// ============================================================================

class _PeopleTab extends StatefulWidget {
  const _PeopleTab({
    required this.db,
    required this.accountType,
    required this.onAddPerson,
    required this.onPrimaryAction,
    required this.onSecondaryAction,
  });

  final AppDatabase db;
  final String accountType;
  final VoidCallback onAddPerson;
  final void Function(AccountBalance entry) onPrimaryAction;
  final void Function(AccountBalance entry) onSecondaryAction;

  @override
  State<_PeopleTab> createState() => _PeopleTabState();
}

class _PeopleTabState extends State<_PeopleTab> {
  final _searchCtrl = TextEditingController();
  String _query = '';

  bool get _isCustomer => widget.accountType == AccountTypes.customer;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _openStatement(AccountBalance entry) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => PersonStatementSheet(
        db: widget.db,
        entry: entry,
        onPrimaryAction: () => widget.onPrimaryAction(entry),
        onSecondaryAction: () => widget.onSecondaryAction(entry),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accentColor =
        _isCustomer ? const Color(0xFFD97706) : const Color(0xFFDC2626);

    return StreamBuilder<List<AccountBalance>>(
      stream: widget.db.watchAccountBalances(accountType: widget.accountType),
      builder: (context, snapshot) {
        final all = snapshot.data ?? const [];
        final totalBalance = all.fold<double>(
          0,
          (sum, item) => sum + item.balanceInBase,
        );
        final filtered = _query.isEmpty
            ? all
            : all.where((item) {
                final q = _query.toLowerCase();
                final nameMatch = item.account.name.toLowerCase().contains(q);
                final phoneMatch =
                    (item.account.phone ?? '').toLowerCase().contains(q);
                return nameMatch || phoneMatch;
              }).toList();

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _searchCtrl,
                          onChanged: (v) => setState(() => _query = v.trim()),
                          decoration: InputDecoration(
                            hintText: _isCustomer
                                ? 'ابحث باسم الزبون أو رقم الجوال...'
                                : 'ابحث باسم المورد أو رقم الجوال...',
                            prefixIcon: const Icon(Icons.search_rounded),
                            suffixIcon: _query.isNotEmpty
                                ? IconButton(
                                    onPressed: () {
                                      _searchCtrl.clear();
                                      setState(() => _query = '');
                                    },
                                    icon: const Icon(Icons.close_rounded),
                                  )
                                : null,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton.icon(
                        onPressed: widget.onAddPerson,
                        icon: const Icon(Icons.add_rounded),
                        label: Text(_isCustomer ? 'زبون جديد' : 'مورد جديد'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: accentColor.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: accentColor.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _isCustomer
                              ? 'إجمالي ديون الزبائن (${all.length})'
                              : 'إجمالي ديون الموردين (${all.length})',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          formatMoney(totalBalance, 'ر.س'),
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                            color: accentColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: filtered.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _isCustomer
                                  ? Icons.people_outline_rounded
                                  : Icons.local_shipping_outlined,
                              size: 56,
                              color: Colors.grey.shade400,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _query.isNotEmpty
                                  ? 'لا توجد نتائج مطابقة للبحث.'
                                  : (_isCustomer
                                      ? 'لا يوجد زبائن مسجلون بعد.'
                                      : 'لا يوجد موردون مسجلون بعد.'),
                              style: TextStyle(color: Colors.grey.shade700),
                            ),
                            if (_query.isEmpty) ...[
                              const SizedBox(height: 12),
                              FilledButton.icon(
                                onPressed: widget.onAddPerson,
                                icon: const Icon(Icons.add_rounded),
                                label: Text(
                                  _isCustomer
                                      ? 'إضافة أول زبون'
                                      : 'إضافة أول مورد',
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final entry = filtered[index];
                        final acc = entry.account;
                        final balance = entry.balanceInAccountCurrency;

                        return Card(
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => _openStatement(entry),
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    children: [
                                      CircleAvatar(
                                        backgroundColor: accentColor.withValues(
                                          alpha: 0.12,
                                        ),
                                        child: Icon(
                                          _isCustomer
                                              ? Icons.person_rounded
                                              : Icons.local_shipping_rounded,
                                          color: accentColor,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              acc.name,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 16,
                                              ),
                                            ),
                                            if (acc.phone != null &&
                                                acc.phone!.isNotEmpty)
                                              Row(
                                                children: [
                                                  Icon(
                                                    Icons.phone_outlined,
                                                    size: 14,
                                                    color: Colors.grey.shade600,
                                                  ),
                                                  const SizedBox(width: 4),
                                                  Text(
                                                    acc.phone!,
                                                    style: TextStyle(
                                                      color:
                                                          Colors.grey.shade600,
                                                      fontSize: 13,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                          ],
                                        ),
                                      ),
                                      Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.end,
                                        children: [
                                          Text(
                                            balance > 0
                                                ? (_isCustomer
                                                    ? 'عليه'
                                                    : 'له عليك')
                                                : 'مسدّد',
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: balance > 0
                                                  ? accentColor
                                                  : Colors.teal.shade700,
                                            ),
                                          ),
                                          Text(
                                            '${balance.toStringAsFixed(2)} ${acc.currencyCode}',
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 16,
                                              color: balance > 0
                                                  ? accentColor
                                                  : Colors.teal.shade700,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: OutlinedButton.icon(
                                          onPressed: () =>
                                              widget.onPrimaryAction(entry),
                                          icon: Icon(
                                            _isCustomer
                                                ? Icons.post_add_rounded
                                                : Icons.shopping_bag_outlined,
                                            size: 18,
                                          ),
                                          label: Text(
                                            _isCustomer
                                                ? 'سجّل عليه دين'
                                                : 'سجّل له فاتورة',
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: FilledButton.tonalIcon(
                                          onPressed: () =>
                                              widget.onSecondaryAction(entry),
                                          icon: Icon(
                                            _isCustomer
                                                ? Icons.payments_rounded
                                                : Icons.send_rounded,
                                            size: 18,
                                          ),
                                          label: Text(
                                            _isCustomer
                                                ? 'استلمت منه'
                                                : 'سددت له',
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

// ============================================================================
// التبويب 4: السجل اليومي (بلغة بسيطة خالية من أي مصطلحات محاسبية)
// ============================================================================

class _DailyLogTab extends StatefulWidget {
  const _DailyLogTab({
    required this.db,
    required this.syncService,
  });

  final AppDatabase db;
  final SyncService syncService;

  @override
  State<_DailyLogTab> createState() => _DailyLogTabState();
}

class _DailyLogTabState extends State<_DailyLogTab> {
  String _filter = 'ALL'; // ALL, TODAY, INCOME, OUTGOING

  Future<void> _confirmDelete(TransactionWithAccounts item) async {
    final (title, _, _, _) = describeMovement(item);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('حذف الحركة'),
        content: Text(
          'هل تريد حذف "$title" بمبلغ ${item.transaction.amount.toStringAsFixed(2)} ${item.transaction.currencyCode}؟',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await widget.db.softDeleteTransaction(item.transaction.id);
      widget.syncService.scheduleSync();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                FilterChip(
                  selected: _filter == 'ALL',
                  label: const Text('كل الحركات'),
                  onSelected: (_) => setState(() => _filter = 'ALL'),
                ),
                const SizedBox(width: 8),
                FilterChip(
                  selected: _filter == 'TODAY',
                  label: const Text('اليوم فقط'),
                  onSelected: (_) => setState(() => _filter = 'TODAY'),
                ),
                const SizedBox(width: 8),
                FilterChip(
                  selected: _filter == 'INCOME',
                  label: const Text('المبيعات والتحصيل'),
                  onSelected: (_) => setState(() => _filter = 'INCOME'),
                ),
                const SizedBox(width: 8),
                FilterChip(
                  selected: _filter == 'OUTGOING',
                  label: const Text('المشتريات والمصاريف'),
                  onSelected: (_) => setState(() => _filter = 'OUTGOING'),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: StreamBuilder<List<TransactionWithAccounts>>(
            stream: widget.db.watchRecentTransactions(limit: 150),
            builder: (context, snapshot) {
              final all = snapshot.data ?? const [];
              final now = DateTime.now();
              final startOfToday = DateTime(now.year, now.month, now.day);

              final items = all.where((item) {
                final tx = item.transaction;
                return switch (_filter) {
                  'TODAY' => !tx.txDate.toLocal().isBefore(startOfToday),
                  'INCOME' => tx.txType == TransactionTypes.dailySale ||
                      tx.txType == TransactionTypes.creditSale ||
                      tx.txType == TransactionTypes.customerPay,
                  'OUTGOING' => tx.txType == TransactionTypes.purchaseCash ||
                      tx.txType == TransactionTypes.purchaseCredit ||
                      tx.txType == TransactionTypes.supplierPay ||
                      tx.txType == TransactionTypes.expense,
                  _ => true,
                };
              }).toList();

              if (items.isEmpty) {
                return Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.history_rounded,
                        size: 56,
                        color: Colors.grey.shade400,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'لا توجد حركات في هذا التصنيف حالياً.',
                        style: TextStyle(color: Colors.grey.shade600),
                      ),
                    ],
                  ),
                );
              }

              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                itemCount: items.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (context, index) {
                  final item = items[index];
                  return Card(
                    child: _MovementTile(
                      item: item,
                      onDelete: () => _confirmDelete(item),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

class _MovementTile extends StatelessWidget {
  const _MovementTile({
    required this.item,
    this.onDelete,
  });

  final TransactionWithAccounts item;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final tx = item.transaction;
    final (title, subtitle, icon, color) = describeMovement(item);
    final dateStr =
        intl.DateFormat('yyyy/MM/dd - HH:mm').format(tx.txDate.toLocal());

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      leading: CircleAvatar(
        backgroundColor: color.withValues(alpha: 0.12),
        child: Icon(icon, color: color, size: 20),
      ),
      title: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          Text(
            '${tx.amount.toStringAsFixed(2)} ${tx.currencyCode}',
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (subtitle.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: Colors.grey.shade700),
            ),
          ],
          const SizedBox(height: 3),
          Row(
            children: [
              Text(
                dateStr,
                style: TextStyle(fontSize: 11.5, color: Colors.grey.shade500),
              ),
              const SizedBox(width: 8),
              Icon(
                tx.isSynced
                    ? Icons.cloud_done_outlined
                    : Icons.cloud_upload_outlined,
                size: 14,
                color: tx.isSynced ? Colors.teal : Colors.amber.shade800,
              ),
            ],
          ),
        ],
      ),
      trailing: onDelete != null
          ? IconButton(
              tooltip: 'حذف الحركة',
              icon: Icon(Icons.delete_outline, color: Colors.red.shade400),
              onPressed: onDelete,
            )
          : null,
    );
  }
}
