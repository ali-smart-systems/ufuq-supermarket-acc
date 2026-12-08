import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:sqlite3_flutter_libs/sqlite3_flutter_libs.dart';
import 'package:uuid/uuid.dart';

part 'database.g.dart';

/// أنواع الحسابات المطابقة لقيود جدول accounts في Supabase.
abstract final class AccountTypes {
  static const String cash = 'CASH';
  static const String bank = 'BANK';
  static const String customer = 'CUSTOMER';
  static const String supplier = 'SUPPLIER';
  static const String expense = 'EXPENSE';
  static const String revenue = 'REVENUE';
  static const String equity = 'EQUITY';

  static const List<String> all = [
    cash,
    bank,
    customer,
    supplier,
    expense,
    revenue,
    equity,
  ];

  /// الحسابات ذات الطبيعة المدينة (الأصول والمصروفات):
  /// المدين يزيد الرصيد والدائن ينقصه.
  static bool isDebitNormal(String type) {
    return type == cash ||
        type == bank ||
        type == customer ||
        type == expense;
  }

  static String labelAr(String type) {
    return switch (type) {
      cash => 'الدرج (كاش)',
      bank => 'البنك / التحويلات',
      customer => 'زبون',
      supplier => 'مورد',
      expense => 'مصاريف ومشتريات',
      revenue => 'المبيعات',
      equity => 'سحوبات شخصية',
      _ => type,
    };
  }
}

/// أنواع القيود المحاسبية المطابقة لقيود جدول transactions في Supabase.
abstract final class TransactionTypes {
  static const String dailySale = 'DAILY_SALE';
  static const String creditSale = 'CREDIT_SALE';
  static const String customerPay = 'CUSTOMER_PAY';
  static const String purchaseCash = 'PURCHASE_CASH';
  static const String purchaseCredit = 'PURCHASE_CREDIT';
  static const String supplierPay = 'SUPPLIER_PAY';
  static const String expense = 'EXPENSE';
  static const String transfer = 'TRANSFER';
  static const String ownerDraw = 'OWNER_DRAW';

  static const List<String> all = [
    dailySale,
    creditSale,
    customerPay,
    purchaseCash,
    purchaseCredit,
    supplierPay,
    expense,
    transfer,
    ownerDraw,
  ];

  static String labelAr(String type) {
    return switch (type) {
      dailySale => 'دخل اليوم (كاش)',
      creditSale => 'دين على زبون',
      customerPay => 'استلام من زبون',
      purchaseCash => 'شراء بضاعة كاش',
      purchaseCredit => 'شراء بضاعة (دين للمورد)',
      supplierPay => 'سداد لمورد',
      expense => 'مصروف',
      transfer => 'تحويل درج / بنك',
      ownerDraw => 'سحب شخصي',
      _ => type,
    };
  }
}

// ============================================================================
// جداول Drift المطابقة 100% لجداول Supabase مع الحقل المحلي isSynced
// ============================================================================

/// 1. جدول العملات (currencies)
@DataClassName('Currency')
class Currencies extends Table {
  TextColumn get code => text()();
  TextColumn get name => text()();
  TextColumn get symbol => text()();
  RealColumn get exchangeRate => real().withDefault(const Constant(1.0))();
  BoolColumn get isBase => boolean().withDefault(const Constant(false))();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  /// حقل محلي لتتبع حالة المزامنة مع Supabase
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {code};
}

/// 2. جدول الحسابات (accounts)
@DataClassName('Account')
class Accounts extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get accountType => text()();
  TextColumn get currencyCode =>
      text().references(Currencies, #code)();
  TextColumn get phone => text().nullable()();
  RealColumn get creditLimit => real().withDefault(const Constant(0.0))();
  TextColumn get notes => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  /// حقل محلي لتتبع حالة المزامنة مع Supabase
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// 3. جدول القيود والعمليات المالية (transactions)
@DataClassName('TransactionEntry')
class Transactions extends Table {
  TextColumn get id => text()();
  TextColumn get txType => text()();
  @ReferenceName('debitTransactions')
  TextColumn get debitAccountId => text().references(Accounts, #id)();
  @ReferenceName('creditTransactions')
  TextColumn get creditAccountId => text().references(Accounts, #id)();
  RealColumn get amount => real()();
  TextColumn get currencyCode => text().references(Currencies, #code)();
  RealColumn get exchangeRate => real().withDefault(const Constant(1.0))();
  DateTimeColumn get txDate => dateTime().withDefault(currentDateAndTime)();
  TextColumn get description => text().nullable()();
  TextColumn get referenceNo => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  /// حقل محلي لتتبع حالة المزامنة مع Supabase
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// جدول محلي لحفظ توقيت آخر سحب (Pull) لكل جدول أثناء المزامنة
@DataClassName('SyncMetaEntry')
class SyncMetadata extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

// ============================================================================
// نماذج العرض والتقارير اللحظية
// ============================================================================

class AccountBalance {
  const AccountBalance({
    required this.account,
    required this.debitTotalBase,
    required this.creditTotalBase,
    required this.balanceInBase,
    required this.balanceInAccountCurrency,
  });

  final Account account;
  final double debitTotalBase;
  final double creditTotalBase;

  /// الرصيد بالعملة الأساسية للنظام (موجب وفق طبيعة الحساب)
  final double balanceInBase;

  /// الرصيد بعملة الحساب نفسه
  final double balanceInAccountCurrency;
}

class TransactionWithAccounts {
  const TransactionWithAccounts({
    required this.transaction,
    required this.debitAccountName,
    required this.creditAccountName,
  });

  final TransactionEntry transaction;
  final String debitAccountName;
  final String creditAccountName;
}

class StatementEntry {
  const StatementEntry({
    required this.movement,
    required this.isCharge,
    required this.amountInAccountCurrency,
    required this.signedAmount,
    required this.runningBalanceAfter,
  });

  final TransactionWithAccounts movement;

  /// true = دين على الزبون أو فاتورة شراء من المورد (يزيد الرصيد)
  /// false = دفعة / تحصيل / سداد (ينقص الرصيد)
  final bool isCharge;

  /// قيمة الحركة بعملة حساب الزبون/المورد
  final double amountInAccountCurrency;

  /// القيمة بإشارتها (+ للدين/الفاتورة، - للدفعة/السداد)
  final double signedAmount;

  /// الرصيد التراكمي المتبقي بعد هذه الحركة مباشرة
  final double runningBalanceAfter;
}

class AccountStatementData {
  const AccountStatementData({
    required this.account,
    required this.currencySymbol,
    required this.currentBalance,
    required this.totalCharges,
    required this.totalPayments,
    required this.entriesChronological,
  });

  final Account account;
  final String currencySymbol;

  /// الرصيد النهائي الحالي:
  /// للزبون: موجب = باقي عليه لكم | سالب = له رصيد عندكم
  /// للمورد: موجب = له رصيد عندكم | سالب = باقي لكم عليه
  final double currentBalance;

  /// إجمالي الديون (للزبون) أو إجمالي الفواتير (للمورد)
  final double totalCharges;

  /// إجمالي التحصيلات (للزبون) أو إجمالي المدفوعات (للمورد)
  final double totalPayments;

  /// الحركات مرتبة زمنياً من الأقدم للأحدث مع الرصيد التراكمي الدقيق بعد كل حركة
  final List<StatementEntry> entriesChronological;
}

class DashboardSummary {
  const DashboardSummary({
    required this.baseCurrencyCode,
    required this.baseCurrencySymbol,
    required this.cashTotal,
    required this.bankTotal,
    required this.customersReceivable,
    required this.suppliersPayable,
    required this.todaySales,
    required this.todayPurchases,
    required this.todayExpenses,
    required this.monthSales,
    required this.monthExpenses,
    required this.pendingSyncCount,
  });

  final String baseCurrencyCode;
  final String baseCurrencySymbol;
  final double cashTotal;
  final double bankTotal;
  final double customersReceivable;
  final double suppliersPayable;
  final double todaySales;
  final double todayPurchases;
  final double todayExpenses;
  final double monthSales;
  final double monthExpenses;
  final int pendingSyncCount;

  double get totalLiquidity => cashTotal + bankTotal;
  double get todayNetCashFlow => todaySales - todayExpenses;
}

// ============================================================================
// قاعدة البيانات المحلية AppDatabase
// ============================================================================

@DriftDatabase(tables: [Currencies, Accounts, Transactions, SyncMetadata])
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _openConnection());

  final Uuid _uuid = const Uuid();

  @override
  int get schemaVersion => 1;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (Migrator m) async {
          await m.createAll();
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
        },
      );

  // معرفات UUID ثابتة للحسابات الأساسية لتجنب التكرار عند المزامنة بين اللابتوب والهاتف
  static final String defaultCashAccountId =
      const Uuid().v5(Namespace.url.value, 'ufuq_grocery_acc:account:cash_main');
  static final String defaultBankAccountId =
      const Uuid().v5(Namespace.url.value, 'ufuq_grocery_acc:account:bank_main');
  static final String defaultSalesAccountId =
      const Uuid().v5(Namespace.url.value, 'ufuq_grocery_acc:account:sales_main');
  static final String defaultPurchasesAccountId = const Uuid()
      .v5(Namespace.url.value, 'ufuq_grocery_acc:account:purchases_main');
  static final String defaultExpensesAccountId = const Uuid()
      .v5(Namespace.url.value, 'ufuq_grocery_acc:account:expenses_main');

  // --------------------------------------------------------------------------
  // التهيئة الافتراضية الأولية (تعمل تلقائياً فور فتح التطبيق إذا كانت القاعدة فارغة)
  // --------------------------------------------------------------------------

  Future<void> ensureDefaultDataIfEmpty() async {
    final existingCurrencies = await select(currencies).get();
    String baseCode = 'SAR';

    if (existingCurrencies.isEmpty) {
      final now = DateTime.now().toUtc();
      await into(currencies).insertOnConflictUpdate(
        CurrenciesCompanion.insert(
          code: 'SAR',
          name: 'ريال سعودي',
          symbol: 'ر.س',
          exchangeRate: const Value(1.0),
          isBase: const Value(true),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );
    } else {
      final base = existingCurrencies.where((c) => c.isBase).firstOrNull ??
          existingCurrencies.first;
      baseCode = base.code;
    }

    final existingAccounts = await (select(accounts)
          ..where((a) => a.deletedAt.isNull()))
        .get();

    if (existingAccounts.isEmpty) {
      final now = DateTime.now().toUtc();
      final starters = <(String, String, String)>[
        (defaultCashAccountId, 'الدرج الرئيسي', AccountTypes.cash),
        (defaultBankAccountId, 'البنك / التحويلات', AccountTypes.bank),
        (defaultSalesAccountId, 'المبيعات', AccountTypes.revenue),
        (defaultPurchasesAccountId, 'المشتريات', AccountTypes.expense),
        (defaultExpensesAccountId, 'المصاريف', AccountTypes.expense),
      ];

      await batch((b) {
        for (final (id, name, type) in starters) {
          b.insert(
            accounts,
            AccountsCompanion.insert(
              id: id,
              name: name,
              accountType: type,
              currencyCode: baseCode,
              creditLimit: const Value(0.0),
              isActive: const Value(true),
              createdAt: Value(now),
              updatedAt: Value(now),
              isSynced: const Value(false),
            ),
            mode: InsertMode.insertOrIgnore,
          );
        }
      });
    }
  }

  /// استرجاع أو إنشاء الحسابات الأساسية التي تعمل في الخلفية تلقائياً
  Future<Account> _getOrCreateSystemAccount({
    required String preferredId,
    required String defaultName,
    required String accountType,
    bool Function(Account)? matcher,
  }) async {
    final byId = await (select(accounts)
          ..where((a) => a.id.equals(preferredId) & a.deletedAt.isNull()))
        .getSingleOrNull();
    if (byId != null) return byId;

    final candidates = await (select(accounts)
          ..where(
            (a) =>
                a.accountType.equals(accountType) &
                a.deletedAt.isNull() &
                a.isActive.equals(true),
          ))
        .get();

    if (candidates.isNotEmpty) {
      if (matcher != null) {
        final matched = candidates.where(matcher).firstOrNull;
        if (matched != null) return matched;
      } else {
        return candidates.first;
      }
    }

    await ensureDefaultDataIfEmpty();
    final base = await getBaseCurrency();
    final now = DateTime.now().toUtc();

    await into(accounts).insertOnConflictUpdate(
      AccountsCompanion.insert(
        id: preferredId,
        name: defaultName,
        accountType: accountType,
        currencyCode: base?.code ?? 'SAR',
        creditLimit: const Value(0.0),
        isActive: const Value(true),
        createdAt: Value(now),
        updatedAt: Value(now),
        isSynced: const Value(false),
      ),
    );

    return (select(accounts)..where((a) => a.id.equals(preferredId)))
        .getSingle();
  }

  Future<Account> getOrCreateMainCashAccount() => _getOrCreateSystemAccount(
        preferredId: defaultCashAccountId,
        defaultName: 'الدرج الرئيسي',
        accountType: AccountTypes.cash,
      );

  Future<Account> getOrCreateMainBankAccount() => _getOrCreateSystemAccount(
        preferredId: defaultBankAccountId,
        defaultName: 'البنك / التحويلات',
        accountType: AccountTypes.bank,
      );

  Future<Account> getOrCreateSalesAccount() => _getOrCreateSystemAccount(
        preferredId: defaultSalesAccountId,
        defaultName: 'المبيعات',
        accountType: AccountTypes.revenue,
      );

  Future<Account> getOrCreatePurchasesAccount() => _getOrCreateSystemAccount(
        preferredId: defaultPurchasesAccountId,
        defaultName: 'المشتريات',
        accountType: AccountTypes.expense,
        matcher: (a) => a.name.contains('مشتري') || a.name.contains('بضاع'),
      );

  Future<Account> getOrCreateExpensesAccount() => _getOrCreateSystemAccount(
        preferredId: defaultExpensesAccountId,
        defaultName: 'المصاريف',
        accountType: AccountTypes.expense,
        matcher: (a) => a.name.contains('مصاري') || a.name.contains('مصروف'),
      );

  // --------------------------------------------------------------------------
  // إدارة العملات
  // --------------------------------------------------------------------------

  Stream<List<Currency>> watchCurrencies() {
    return (select(currencies)
          ..orderBy([
            (c) => OrderingTerm(expression: c.isBase, mode: OrderingMode.desc),
            (c) => OrderingTerm(expression: c.code),
          ]))
        .watch();
  }

  Future<Currency?> getBaseCurrency() async {
    final base = await (select(currencies)
          ..where((c) => c.isBase.equals(true))
          ..limit(1))
        .getSingleOrNull();
    if (base != null) return base;
    return (select(currencies)..limit(1)).getSingleOrNull();
  }

  Future<void> saveCurrency({
    required String code,
    required String name,
    required String symbol,
    required double exchangeRate,
    bool isBase = false,
  }) async {
    final now = DateTime.now().toUtc();
    await transaction(() async {
      if (isBase) {
        await (update(currencies)..where((c) => c.isBase.equals(true))).write(
          CurrenciesCompanion(
            isBase: const Value(false),
            updatedAt: Value(now),
            isSynced: const Value(false),
          ),
        );
      }
      await into(currencies).insertOnConflictUpdate(
        CurrenciesCompanion.insert(
          code: code.trim().toUpperCase(),
          name: name.trim(),
          symbol: symbol.trim(),
          exchangeRate: Value(exchangeRate),
          isBase: Value(isBase),
          updatedAt: Value(now),
          isSynced: const Value(false),
        ),
      );
    });
  }

  // --------------------------------------------------------------------------
  // إدارة الحسابات (عملاء، موردون، صناديق، بنوك، مصروفات...)
  // --------------------------------------------------------------------------

  Stream<List<Account>> watchActiveAccounts({String? accountType}) {
    final query = select(accounts)
      ..where((a) => a.deletedAt.isNull() & a.isActive.equals(true));
    if (accountType != null) {
      query.where((a) => a.accountType.equals(accountType));
    }
    query.orderBy([
      (a) => OrderingTerm(expression: a.accountType),
      (a) => OrderingTerm(expression: a.name),
    ]);
    return query.watch();
  }

  Future<String> createAccount({
    required String name,
    required String accountType,
    String? currencyCode,
    String? phone,
    double creditLimit = 0.0,
    String? notes,
  }) async {
    assert(
      AccountTypes.all.contains(accountType),
      'نوع الحساب غير صالح: $accountType',
    );
    final base = await getBaseCurrency();
    final resolvedCurrency = currencyCode ?? base?.code ?? 'SAR';
    final now = DateTime.now().toUtc();
    final id = _uuid.v4();

    await into(accounts).insert(
      AccountsCompanion.insert(
        id: id,
        name: name.trim(),
        accountType: accountType,
        currencyCode: resolvedCurrency,
        phone: Value(phone?.trim().isEmpty ?? true ? null : phone?.trim()),
        creditLimit: Value(creditLimit),
        notes: Value(notes?.trim().isEmpty ?? true ? null : notes?.trim()),
        isActive: const Value(true),
        createdAt: Value(now),
        updatedAt: Value(now),
        isSynced: const Value(false),
      ),
    );
    return id;
  }

  Future<void> updateAccount({
    required String id,
    required String name,
    String? phone,
    double? creditLimit,
    String? notes,
    bool? isActive,
  }) async {
    final now = DateTime.now().toUtc();
    await (update(accounts)..where((a) => a.id.equals(id))).write(
      AccountsCompanion(
        name: Value(name.trim()),
        phone: Value(phone?.trim().isEmpty ?? true ? null : phone?.trim()),
        creditLimit:
            creditLimit != null ? Value(creditLimit) : const Value.absent(),
        notes: Value(notes?.trim().isEmpty ?? true ? null : notes?.trim()),
        isActive: isActive != null ? Value(isActive) : const Value.absent(),
        updatedAt: Value(now),
        isSynced: const Value(false),
      ),
    );
  }

  Future<void> softDeleteAccount(String id) async {
    final now = DateTime.now().toUtc();
    await (update(accounts)..where((a) => a.id.equals(id))).write(
      AccountsCompanion(
        isActive: const Value(false),
        deletedAt: Value(now),
        updatedAt: Value(now),
        isSynced: const Value(false),
      ),
    );
  }

  // --------------------------------------------------------------------------
  // احتساب الأرصدة اللحظية وملخص لوحة المتابعة
  // --------------------------------------------------------------------------

  /// احتساب رصيد حساب معين بالعملة الأساسية (لحظياً)
  Future<double> getAccountBalance(String accountId) async {
    final account = await (select(accounts)
          ..where((a) => a.id.equals(accountId)))
        .getSingleOrNull();
    if (account == null) return 0.0;

    final debitRow = await customSelect(
      '''
      SELECT COALESCE(SUM(amount * exchange_rate), 0.0) AS total
      FROM transactions
      WHERE debit_account_id = ? AND deleted_at IS NULL
      ''',
      variables: [Variable.withString(accountId)],
      readsFrom: {transactions},
    ).getSingle();

    final creditRow = await customSelect(
      '''
      SELECT COALESCE(SUM(amount * exchange_rate), 0.0) AS total
      FROM transactions
      WHERE credit_account_id = ? AND deleted_at IS NULL
      ''',
      variables: [Variable.withString(accountId)],
      readsFrom: {transactions},
    ).getSingle();

    final debit = debitRow.read<double>('total');
    final credit = creditRow.read<double>('total');

    return AccountTypes.isDebitNormal(account.accountType)
        ? (debit - credit)
        : (credit - debit);
  }

  /// متابعة رصيد حساب واحد لحظياً كـ Stream
  Stream<double> watchAccountBalance(String accountId) {
    return customSelect(
      '''
      SELECT
        a.account_type AS account_type,
        COALESCE((
          SELECT SUM(t.amount * t.exchange_rate)
          FROM transactions t
          WHERE t.debit_account_id = a.id AND t.deleted_at IS NULL
        ), 0.0) AS debit_total,
        COALESCE((
          SELECT SUM(t.amount * t.exchange_rate)
          FROM transactions t
          WHERE t.credit_account_id = a.id AND t.deleted_at IS NULL
        ), 0.0) AS credit_total
      FROM accounts a
      WHERE a.id = ?
      ''',
      variables: [Variable.withString(accountId)],
      readsFrom: {accounts, transactions},
    ).watchSingleOrNull().map((row) {
      if (row == null) return 0.0;
      final type = row.read<String>('account_type');
      final debit = row.read<double>('debit_total');
      final credit = row.read<double>('credit_total');
      return AccountTypes.isDebitNormal(type)
          ? (debit - credit)
          : (credit - debit);
    });
  }

  /// متابعة أرصدة كافة الحسابات النشطة (أو نوع محدد منها) لحظياً
  Stream<List<AccountBalance>> watchAccountBalances({String? accountType}) {
    final whereType = accountType != null ? 'AND a.account_type = ?' : '';
    final vars = <Variable<Object>>[
      if (accountType != null) Variable.withString(accountType),
    ];

    return customSelect(
      '''
      SELECT
        a.id,
        a.name,
        a.account_type,
        a.currency_code,
        a.phone,
        a.credit_limit,
        a.notes,
        a.is_active,
        a.created_at,
        a.updated_at,
        a.deleted_at,
        a.is_synced,
        COALESCE(c.exchange_rate, 1.0) AS acc_exchange_rate,
        COALESCE((
          SELECT SUM(t.amount * t.exchange_rate)
          FROM transactions t
          WHERE t.debit_account_id = a.id AND t.deleted_at IS NULL
        ), 0.0) AS debit_total_base,
        COALESCE((
          SELECT SUM(t.amount * t.exchange_rate)
          FROM transactions t
          WHERE t.credit_account_id = a.id AND t.deleted_at IS NULL
        ), 0.0) AS credit_total_base
      FROM accounts a
      LEFT JOIN currencies c ON c.code = a.currency_code
      WHERE a.deleted_at IS NULL AND a.is_active = 1 $whereType
      ORDER BY a.account_type ASC, a.name ASC
      ''',
      variables: vars,
      readsFrom: {accounts, transactions, currencies},
    ).watch().map((rows) {
      return rows.map((row) {
        final account = accounts.map(row.data);
        final debitBase = row.read<double>('debit_total_base');
        final creditBase = row.read<double>('credit_total_base');
        final accRate = row.read<double>('acc_exchange_rate');
        final balanceBase = AccountTypes.isDebitNormal(account.accountType)
            ? (debitBase - creditBase)
            : (creditBase - debitBase);
        final balanceNative =
            accRate > 0 ? (balanceBase / accRate) : balanceBase;

        return AccountBalance(
          account: account,
          debitTotalBase: debitBase,
          creditTotalBase: creditBase,
          balanceInBase: balanceBase,
          balanceInAccountCurrency: balanceNative,
        );
      }).toList();
    });
  }

  /// متابعة ملخص لوحة المتابعة الرئيسية لحظياً
  Stream<DashboardSummary> watchDashboardSummary() {
    return customSelect(
      '''
      SELECT 1 AS trigger_col
      FROM currencies
      UNION ALL
      SELECT 1 FROM accounts
      UNION ALL
      SELECT 1 FROM transactions
      LIMIT 1
      ''',
      readsFrom: {currencies, accounts, transactions},
    ).watch().asyncMap((_) => _computeDashboardSummary());
  }

  Future<DashboardSummary> _computeDashboardSummary() async {
    final baseCurrency = await getBaseCurrency();
    final baseCode = baseCurrency?.code ?? 'SAR';
    final baseSymbol = baseCurrency?.symbol ?? 'ر.س';

    final allBalances = await watchAccountBalances().first;

    double cashTotal = 0;
    double bankTotal = 0;
    double customersReceivable = 0;
    double suppliersPayable = 0;

    for (final item in allBalances) {
      switch (item.account.accountType) {
        case AccountTypes.cash:
          cashTotal += item.balanceInBase;
        case AccountTypes.bank:
          bankTotal += item.balanceInBase;
        case AccountTypes.customer:
          customersReceivable += item.balanceInBase;
        case AccountTypes.supplier:
          suppliersPayable += item.balanceInBase;
      }
    }

    final now = DateTime.now();
    final startOfToday = DateTime(now.year, now.month, now.day);
    final startOfMonth = DateTime(now.year, now.month, 1);

    final activeTxs = await (select(transactions)
          ..where((t) => t.deletedAt.isNull()))
        .get();

    double todaySales = 0;
    double todayPurchases = 0;
    double todayExpenses = 0;
    double monthSales = 0;
    double monthExpenses = 0;

    for (final tx in activeTxs) {
      final localDate = tx.txDate.toLocal();
      final amountBase = tx.amount * tx.exchangeRate;
      final isToday = !localDate.isBefore(startOfToday);
      final isThisMonth = !localDate.isBefore(startOfMonth);

      final isSale = tx.txType == TransactionTypes.dailySale ||
          tx.txType == TransactionTypes.creditSale;
      final isPurchase = tx.txType == TransactionTypes.purchaseCash ||
          tx.txType == TransactionTypes.purchaseCredit;
      final isExpense = tx.txType == TransactionTypes.expense;

      if (isToday) {
        if (isSale) todaySales += amountBase;
        if (isPurchase) todayPurchases += amountBase;
        if (isExpense) todayExpenses += amountBase;
      }
      if (isThisMonth) {
        if (isSale) monthSales += amountBase;
        if (isExpense) monthExpenses += amountBase;
      }
    }

    final pendingCount = await getPendingSyncCount();

    return DashboardSummary(
      baseCurrencyCode: baseCode,
      baseCurrencySymbol: baseSymbol,
      cashTotal: cashTotal,
      bankTotal: bankTotal,
      customersReceivable: customersReceivable,
      suppliersPayable: suppliersPayable,
      todaySales: todaySales,
      todayPurchases: todayPurchases,
      todayExpenses: todayExpenses,
      monthSales: monthSales,
      monthExpenses: monthExpenses,
      pendingSyncCount: pendingCount,
    );
  }

  /// متابعة آخر القيود والعمليات مع أسماء الحسابات المدينة والدائنة
  Stream<List<TransactionWithAccounts>> watchRecentTransactions({
    int limit = 25,
  }) {
    return customSelect(
      '''
      SELECT
        t.*,
        COALESCE(da.name, 'حساب غير معروف') AS debit_account_name,
        COALESCE(ca.name, 'حساب غير معروف') AS credit_account_name
      FROM transactions t
      LEFT JOIN accounts da ON da.id = t.debit_account_id
      LEFT JOIN accounts ca ON ca.id = t.credit_account_id
      WHERE t.deleted_at IS NULL
      ORDER BY t.tx_date DESC, t.created_at DESC
      LIMIT ?
      ''',
      variables: [Variable.withInt(limit)],
      readsFrom: {transactions, accounts},
    ).watch().map((rows) {
      return rows.map((row) {
        return TransactionWithAccounts(
          transaction: transactions.map(row.data),
          debitAccountName: row.read<String>('debit_account_name'),
          creditAccountName: row.read<String>('credit_account_name'),
        );
      }).toList();
    });
  }

  /// متابعة كشف حركة زبون أو مورد أو أي حساب محدد لحظياً
  Stream<List<TransactionWithAccounts>> watchAccountTransactions(
    String accountId, {
    int limit = 100,
  }) {
    return customSelect(
      '''
      SELECT
        t.*,
        COALESCE(da.name, 'حساب غير معروف') AS debit_account_name,
        COALESCE(ca.name, 'حساب غير معروف') AS credit_account_name
      FROM transactions t
      LEFT JOIN accounts da ON da.id = t.debit_account_id
      LEFT JOIN accounts ca ON ca.id = t.credit_account_id
      WHERE t.deleted_at IS NULL
        AND (t.debit_account_id = ? OR t.credit_account_id = ?)
      ORDER BY t.tx_date DESC, t.created_at DESC
      LIMIT ?
      ''',
      variables: [
        Variable.withString(accountId),
        Variable.withString(accountId),
        Variable.withInt(limit),
      ],
      readsFrom: {transactions, accounts},
    ).watch().map((rows) {
      return rows.map((row) {
        return TransactionWithAccounts(
          transaction: transactions.map(row.data),
          debitAccountName: row.read<String>('debit_account_name'),
          creditAccountName: row.read<String>('credit_account_name'),
        );
      }).toList();
    });
  }

  /// متابعة كشف حساب تفصيلي لحظي لزبون أو مورد مع احتساب الرصيد التراكمي بعد كل حركة
  Stream<AccountStatementData?> watchAccountStatement(String accountId) {
    return customSelect(
      '''
      SELECT id FROM accounts WHERE id = ?
      UNION ALL
      SELECT id FROM transactions
      WHERE deleted_at IS NULL
        AND (debit_account_id = ? OR credit_account_id = ?)
      LIMIT 1
      ''',
      variables: [
        Variable.withString(accountId),
        Variable.withString(accountId),
        Variable.withString(accountId),
      ],
      readsFrom: {accounts, transactions, currencies},
    ).watch().asyncMap((_) => getAccountStatement(accountId));
  }

  /// جلب كشف الحساب التفصيلي مع احتساب الرصيد التراكمي من الأقدم إلى الأحدث
  Future<AccountStatementData?> getAccountStatement(String accountId) async {
    final account = await (select(accounts)
          ..where((a) => a.id.equals(accountId)))
        .getSingleOrNull();
    if (account == null) return null;

    final currency = await (select(currencies)
          ..where((c) => c.code.equals(account.currencyCode)))
        .getSingleOrNull();
    final currencySymbol = currency?.symbol.isNotEmpty == true
        ? currency!.symbol
        : account.currencyCode;
    final accRate =
        (currency != null && currency.exchangeRate > 0) ? currency.exchangeRate : 1.0;

    final rows = await customSelect(
      '''
      SELECT
        t.*,
        COALESCE(da.name, 'حساب غير معروف') AS debit_account_name,
        COALESCE(ca.name, 'حساب غير معروف') AS credit_account_name
      FROM transactions t
      LEFT JOIN accounts da ON da.id = t.debit_account_id
      LEFT JOIN accounts ca ON ca.id = t.credit_account_id
      WHERE t.deleted_at IS NULL
        AND (t.debit_account_id = ? OR t.credit_account_id = ?)
      ORDER BY t.tx_date ASC, t.created_at ASC, t.id ASC
      ''',
      variables: [
        Variable.withString(accountId),
        Variable.withString(accountId),
      ],
      readsFrom: {transactions, accounts},
    ).get();

    final isDebitNormal = AccountTypes.isDebitNormal(account.accountType);
    double running = 0.0;
    double totalCharges = 0.0;
    double totalPayments = 0.0;
    final entries = <StatementEntry>[];

    for (final row in rows) {
      final tx = transactions.map(row.data);
      final movement = TransactionWithAccounts(
        transaction: tx,
        debitAccountName: row.read<String>('debit_account_name'),
        creditAccountName: row.read<String>('credit_account_name'),
      );

      final amountInAcc = tx.currencyCode == account.currencyCode
          ? tx.amount
          : (tx.amount * tx.exchangeRate) / accRate;

      final isCharge = isDebitNormal
          ? (tx.debitAccountId == account.id)
          : (tx.creditAccountId == account.id);

      final signed = isCharge ? amountInAcc : -amountInAcc;
      if (isCharge) {
        totalCharges += amountInAcc;
      } else {
        totalPayments += amountInAcc;
      }
      running += signed;

      entries.add(
        StatementEntry(
          movement: movement,
          isCharge: isCharge,
          amountInAccountCurrency: amountInAcc,
          signedAmount: signed,
          runningBalanceAfter: running,
        ),
      );
    }

    return AccountStatementData(
      account: account,
      currencySymbol: currencySymbol,
      currentBalance: running,
      totalCharges: totalCharges,
      totalPayments: totalPayments,
      entriesChronological: entries,
    );
  }

  Future<int> getPendingSyncCount() async {
    final row = await customSelect(
      '''
      SELECT
        (SELECT COUNT(*) FROM currencies WHERE is_synced = 0) +
        (SELECT COUNT(*) FROM accounts WHERE is_synced = 0) +
        (SELECT COUNT(*) FROM transactions WHERE is_synced = 0) AS total
      ''',
      readsFrom: {currencies, accounts, transactions},
    ).getSingle();
    return row.read<int>('total');
  }

  Stream<int> watchPendingSyncCount() {
    return customSelect(
      '''
      SELECT
        (SELECT COUNT(*) FROM currencies WHERE is_synced = 0) +
        (SELECT COUNT(*) FROM accounts WHERE is_synced = 0) +
        (SELECT COUNT(*) FROM transactions WHERE is_synced = 0) AS total
      ''',
      readsFrom: {currencies, accounts, transactions},
    ).watchSingle().map((row) => row.read<int>('total'));
  }

  // --------------------------------------------------------------------------
  // تسجيل القيود المحاسبية المبسطة للمالك (Double-Entry Accounting)
  // --------------------------------------------------------------------------

  /// الدالة الأساسية لتسجيل أي قيد مزدوج مع التحقق من صحة المدخلات
  Future<String> recordTransaction({
    required String txType,
    required String debitAccountId,
    required String creditAccountId,
    required double amount,
    String? currencyCode,
    double? exchangeRate,
    DateTime? txDate,
    String? description,
    String? referenceNo,
  }) async {
    if (!TransactionTypes.all.contains(txType)) {
      throw ArgumentError('نوع العملية غير مدعوم: $txType');
    }
    if (amount <= 0) {
      throw ArgumentError('يجب أن يكون المبلغ أكبر من صفر.');
    }
    if (debitAccountId == creditAccountId) {
      throw ArgumentError('لا يمكن أن يكون الحساب المدين والدائن نفس الحساب.');
    }

    String resolvedCode = currencyCode ?? '';
    double resolvedRate = exchangeRate ?? 0;

    if (resolvedCode.isEmpty) {
      final base = await getBaseCurrency();
      resolvedCode = base?.code ?? 'SAR';
      if (resolvedRate <= 0) {
        resolvedRate = base?.exchangeRate ?? 1.0;
      }
    } else if (resolvedRate <= 0) {
      final curr = await (select(currencies)
            ..where((c) => c.code.equals(resolvedCode)))
          .getSingleOrNull();
      resolvedRate = curr?.exchangeRate ?? 1.0;
    }

    final now = DateTime.now().toUtc();
    final id = _uuid.v4();

    await into(transactions).insert(
      TransactionsCompanion.insert(
        id: id,
        txType: txType,
        debitAccountId: debitAccountId,
        creditAccountId: creditAccountId,
        amount: amount,
        currencyCode: resolvedCode,
        exchangeRate: Value(resolvedRate),
        txDate: Value((txDate ?? DateTime.now()).toUtc()),
        description: Value(
          description?.trim().isEmpty ?? true ? null : description?.trim(),
        ),
        referenceNo: Value(
          referenceNo?.trim().isEmpty ?? true ? null : referenceNo?.trim(),
        ),
        createdAt: Value(now),
        updatedAt: Value(now),
        isSynced: const Value(false),
      ),
    );
    return id;
  }

  /// 1. تسجيل مبيعات يومية نقدية / شبكة (مدين: الصندوق أو البنك | دائن: المبيعات)
  Future<String> recordDailySale({
    required double amount,
    required String cashOrBankAccountId,
    required String revenueAccountId,
    String? currencyCode,
    double? exchangeRate,
    DateTime? txDate,
    String? description,
    String? referenceNo,
  }) {
    return recordTransaction(
      txType: TransactionTypes.dailySale,
      debitAccountId: cashOrBankAccountId,
      creditAccountId: revenueAccountId,
      amount: amount,
      currencyCode: currencyCode,
      exchangeRate: exchangeRate,
      txDate: txDate,
      description: description ?? 'مبيعات يومية',
      referenceNo: referenceNo,
    );
  }

  /// 2. تسجيل بيع آجل لعميل (مدين: العميل | دائن: المبيعات)
  Future<String> recordCreditSale({
    required double amount,
    required String customerAccountId,
    required String revenueAccountId,
    String? currencyCode,
    double? exchangeRate,
    DateTime? txDate,
    String? description,
    String? referenceNo,
  }) {
    return recordTransaction(
      txType: TransactionTypes.creditSale,
      debitAccountId: customerAccountId,
      creditAccountId: revenueAccountId,
      amount: amount,
      currencyCode: currencyCode,
      exchangeRate: exchangeRate,
      txDate: txDate,
      description: description ?? 'مبيعات آجلة',
      referenceNo: referenceNo,
    );
  }

  /// 3. تحصيل دفعة من عميل (مدين: الصندوق أو البنك | دائن: العميل)
  Future<String> recordCustomerPayment({
    required double amount,
    required String customerAccountId,
    required String cashOrBankAccountId,
    String? currencyCode,
    double? exchangeRate,
    DateTime? txDate,
    String? description,
    String? referenceNo,
  }) {
    return recordTransaction(
      txType: TransactionTypes.customerPay,
      debitAccountId: cashOrBankAccountId,
      creditAccountId: customerAccountId,
      amount: amount,
      currencyCode: currencyCode,
      exchangeRate: exchangeRate,
      txDate: txDate,
      description: description ?? 'سداد عميل',
      referenceNo: referenceNo,
    );
  }

  /// 4. مشتريات بضاعة نقداً (مدين: مشتريات البضاعة | دائن: الصندوق أو البنك)
  Future<String> recordCashPurchase({
    required double amount,
    required String purchaseAccountId,
    required String cashOrBankAccountId,
    String? currencyCode,
    double? exchangeRate,
    DateTime? txDate,
    String? description,
    String? referenceNo,
  }) {
    return recordTransaction(
      txType: TransactionTypes.purchaseCash,
      debitAccountId: purchaseAccountId,
      creditAccountId: cashOrBankAccountId,
      amount: amount,
      currencyCode: currencyCode,
      exchangeRate: exchangeRate,
      txDate: txDate,
      description: description ?? 'مشتريات بضاعة نقداً',
      referenceNo: referenceNo,
    );
  }

  /// 5. مشتريات بضاعة بالآجل من مورد (مدين: مشتريات البضاعة | دائن: المورد)
  Future<String> recordCreditPurchase({
    required double amount,
    required String purchaseAccountId,
    required String supplierAccountId,
    String? currencyCode,
    double? exchangeRate,
    DateTime? txDate,
    String? description,
    String? referenceNo,
  }) {
    return recordTransaction(
      txType: TransactionTypes.purchaseCredit,
      debitAccountId: purchaseAccountId,
      creditAccountId: supplierAccountId,
      amount: amount,
      currencyCode: currencyCode,
      exchangeRate: exchangeRate,
      txDate: txDate,
      description: description ?? 'مشتريات بضاعة بالآجل',
      referenceNo: referenceNo,
    );
  }

  /// 6. سداد دفعة لمورد (مدين: المورد | دائن: الصندوق أو البنك)
  Future<String> recordSupplierPayment({
    required double amount,
    required String supplierAccountId,
    required String cashOrBankAccountId,
    String? currencyCode,
    double? exchangeRate,
    DateTime? txDate,
    String? description,
    String? referenceNo,
  }) {
    return recordTransaction(
      txType: TransactionTypes.supplierPay,
      debitAccountId: supplierAccountId,
      creditAccountId: cashOrBankAccountId,
      amount: amount,
      currencyCode: currencyCode,
      exchangeRate: exchangeRate,
      txDate: txDate,
      description: description ?? 'سداد مورد',
      referenceNo: referenceNo,
    );
  }

  /// 7. تسجيل مصروف تشغيلي (مدين: حساب المصروف | دائن: الصندوق أو البنك)
  Future<String> recordExpense({
    required double amount,
    required String expenseAccountId,
    required String cashOrBankAccountId,
    String? currencyCode,
    double? exchangeRate,
    DateTime? txDate,
    String? description,
    String? referenceNo,
  }) {
    return recordTransaction(
      txType: TransactionTypes.expense,
      debitAccountId: expenseAccountId,
      creditAccountId: cashOrBankAccountId,
      amount: amount,
      currencyCode: currencyCode,
      exchangeRate: exchangeRate,
      txDate: txDate,
      description: description ?? 'مصروف تشغيلي',
      referenceNo: referenceNo,
    );
  }

  /// 8. تحويل بين الصندوق والبنك (مدين: الحساب المستلم | دائن: الحساب المحوّل منه)
  Future<String> recordTransfer({
    required double amount,
    required String fromAccountId,
    required String toAccountId,
    String? currencyCode,
    double? exchangeRate,
    DateTime? txDate,
    String? description,
    String? referenceNo,
  }) {
    return recordTransaction(
      txType: TransactionTypes.transfer,
      debitAccountId: toAccountId,
      creditAccountId: fromAccountId,
      amount: amount,
      currencyCode: currencyCode,
      exchangeRate: exchangeRate,
      txDate: txDate,
      description: description ?? 'تحويل بين الحسابات',
      referenceNo: referenceNo,
    );
  }

  /// 9. مسحوبات شخصية للمالك (مدين: مسحوبات المالك/حقوق الملكية | دائن: الصندوق أو البنك)
  Future<String> recordOwnerDraw({
    required double amount,
    required String equityAccountId,
    required String cashOrBankAccountId,
    String? currencyCode,
    double? exchangeRate,
    DateTime? txDate,
    String? description,
    String? referenceNo,
  }) {
    return recordTransaction(
      txType: TransactionTypes.ownerDraw,
      debitAccountId: equityAccountId,
      creditAccountId: cashOrBankAccountId,
      amount: amount,
      currencyCode: currencyCode,
      exchangeRate: exchangeRate,
      txDate: txDate,
      description: description ?? 'مسحوبات شخصية للمالك',
      referenceNo: referenceNo,
    );
  }

  /// حذف ناعم (Soft Delete) لقيد مالي مع وضع علامة للمزامنة
  Future<void> softDeleteTransaction(String id) async {
    final now = DateTime.now().toUtc();
    await (update(transactions)..where((t) => t.id.equals(id))).write(
      TransactionsCompanion(
        deletedAt: Value(now),
        updatedAt: Value(now),
        isSynced: const Value(false),
      ),
    );
  }

  // --------------------------------------------------------------------------
  // دوال مساعدة لخدمة المزامنة (SyncService)
  // --------------------------------------------------------------------------

  Future<List<Currency>> getUnsyncedCurrencies() {
    return (select(currencies)..where((c) => c.isSynced.equals(false))).get();
  }

  Future<List<Account>> getUnsyncedAccounts() {
    return (select(accounts)..where((a) => a.isSynced.equals(false))).get();
  }

  Future<List<TransactionEntry>> getUnsyncedTransactions() {
    return (select(transactions)..where((t) => t.isSynced.equals(false))).get();
  }

  Future<void> markCurrenciesSynced(List<String> codes) async {
    if (codes.isEmpty) return;
    await (update(currencies)..where((c) => c.code.isIn(codes))).write(
      const CurrenciesCompanion(isSynced: Value(true)),
    );
  }

  Future<void> markAccountsSynced(List<String> ids) async {
    if (ids.isEmpty) return;
    await (update(accounts)..where((a) => a.id.isIn(ids))).write(
      const AccountsCompanion(isSynced: Value(true)),
    );
  }

  Future<void> markTransactionsSynced(List<String> ids) async {
    if (ids.isEmpty) return;
    await (update(transactions)..where((t) => t.id.isIn(ids))).write(
      const TransactionsCompanion(isSynced: Value(true)),
    );
  }

  /// دمج العملات المسحوبة من Supabase وفق قاعدة الأحدث يفوز (Last-Write-Wins)
  Future<int> upsertCurrenciesFromRemote(
    List<CurrenciesCompanion> remoteItems,
  ) async {
    int applied = 0;
    await transaction(() async {
      for (final item in remoteItems) {
        final code = item.code.value;
        final remoteUpdated = item.updatedAt.value.toUtc();
        final local = await (select(currencies)
              ..where((c) => c.code.equals(code)))
            .getSingleOrNull();

        if (local != null &&
            !local.isSynced &&
            local.updatedAt.toUtc().isAfter(remoteUpdated)) {
          continue;
        }

        await into(currencies).insertOnConflictUpdate(
          item.copyWith(isSynced: const Value(true)),
        );
        applied++;
      }
    });
    return applied;
  }

  /// دمج الحسابات المسحوبة من Supabase وفق قاعدة الأحدث يفوز (Last-Write-Wins)
  Future<int> upsertAccountsFromRemote(
    List<AccountsCompanion> remoteItems,
  ) async {
    int applied = 0;
    await transaction(() async {
      for (final item in remoteItems) {
        final id = item.id.value;
        final remoteUpdated = item.updatedAt.value.toUtc();
        final local = await (select(accounts)..where((a) => a.id.equals(id)))
            .getSingleOrNull();

        if (local != null &&
            !local.isSynced &&
            local.updatedAt.toUtc().isAfter(remoteUpdated)) {
          continue;
        }

        await into(accounts).insertOnConflictUpdate(
          item.copyWith(isSynced: const Value(true)),
        );
        applied++;
      }
    });
    return applied;
  }

  /// دمج القيود المسحوبة من Supabase وفق قاعدة الأحدث يفوز (Last-Write-Wins)
  Future<int> upsertTransactionsFromRemote(
    List<TransactionsCompanion> remoteItems,
  ) async {
    int applied = 0;
    await transaction(() async {
      for (final item in remoteItems) {
        final id = item.id.value;
        final remoteUpdated = item.updatedAt.value.toUtc();
        final local = await (select(transactions)
              ..where((t) => t.id.equals(id)))
            .getSingleOrNull();

        if (local != null &&
            !local.isSynced &&
            local.updatedAt.toUtc().isAfter(remoteUpdated)) {
          continue;
        }

        await into(transactions).insertOnConflictUpdate(
          item.copyWith(isSynced: const Value(true)),
        );
        applied++;
      }
    });
    return applied;
  }

  Future<DateTime?> getSyncMetaTimestamp(String key) async {
    final row = await (select(syncMetadata)..where((m) => m.key.equals(key)))
        .getSingleOrNull();
    if (row == null) return null;
    return DateTime.tryParse(row.value)?.toUtc();
  }

  Future<void> setSyncMetaTimestamp(String key, DateTime value) async {
    await into(syncMetadata).insertOnConflictUpdate(
      SyncMetadataCompanion.insert(
        key: key,
        value: value.toUtc().toIso8601String(),
      ),
    );
  }
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, 'ufuq_grocery_acc.sqlite'));

    if (Platform.isAndroid) {
      await applyWorkaroundToOpenSqlite3OnOldAndroidVersions();
    }

    final cachebase = (await getTemporaryDirectory()).path;
    sqlite3.tempDirectory = cachebase;

    return NativeDatabase.createInBackground(file);
  });
}
