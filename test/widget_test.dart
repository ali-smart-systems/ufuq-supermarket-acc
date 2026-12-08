import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ufuq_grocery_acc/data/local/database.dart';
import 'package:ufuq_grocery_acc/ui/person_statement_screen.dart';

void main() {
  late AppDatabase db;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await db.ensureDefaultDataIfEmpty();
  });

  tearDown(() async {
    await db.close();
  });

  test('auto-seeds base currency and essential accounts idempotently', () async {
    await db.ensureDefaultDataIfEmpty();

    final base = await db.getBaseCurrency();
    expect(base, isNotNull);
    expect(base!.code, 'SAR');

    final cash = await db.getOrCreateMainCashAccount();
    final bank = await db.getOrCreateMainBankAccount();
    final sales = await db.getOrCreateSalesAccount();
    final purchases = await db.getOrCreatePurchasesAccount();
    final expenses = await db.getOrCreateExpensesAccount();

    expect(cash.id, AppDatabase.defaultCashAccountId);
    expect(bank.id, AppDatabase.defaultBankAccountId);
    expect(sales.id, AppDatabase.defaultSalesAccountId);
    expect(purchases.id, AppDatabase.defaultPurchasesAccountId);
    expect(expenses.id, AppDatabase.defaultExpensesAccountId);
  });

  test('double-entry balances and person statements update accurately', () async {
    final cash = await db.getOrCreateMainCashAccount();
    final bank = await db.getOrCreateMainBankAccount();
    final sales = await db.getOrCreateSalesAccount();
    final purchases = await db.getOrCreatePurchasesAccount();
    final expenses = await db.getOrCreateExpensesAccount();

    final customerId = await db.createAccount(
      name: 'أبو محمد',
      accountType: AccountTypes.customer,
      phone: '0501234567',
    );
    final supplierId = await db.createAccount(
      name: 'مورد الألبان',
      accountType: AccountTypes.supplier,
      phone: '0557654321',
    );

    await db.recordDailySale(
      amount: 500,
      cashOrBankAccountId: cash.id,
      revenueAccountId: sales.id,
    );
    await db.recordCreditSale(
      amount: 200,
      customerAccountId: customerId,
      revenueAccountId: sales.id,
    );
    await db.recordCustomerPayment(
      amount: 75,
      customerAccountId: customerId,
      cashOrBankAccountId: bank.id,
    );
    await db.recordCreditPurchase(
      amount: 300,
      purchaseAccountId: purchases.id,
      supplierAccountId: supplierId,
    );
    await db.recordSupplierPayment(
      amount: 100,
      supplierAccountId: supplierId,
      cashOrBankAccountId: cash.id,
    );
    await db.recordExpense(
      amount: 50,
      expenseAccountId: expenses.id,
      cashOrBankAccountId: cash.id,
      description: 'كهرباء',
    );

    expect(await db.getAccountBalance(cash.id), closeTo(350.0, 0.001));
    expect(await db.getAccountBalance(bank.id), closeTo(75.0, 0.001));
    expect(await db.getAccountBalance(customerId), closeTo(125.0, 0.001));
    expect(await db.getAccountBalance(supplierId), closeTo(200.0, 0.001));

    final summary = await db.watchDashboardSummary().first;
    expect(summary.cashTotal, closeTo(350.0, 0.001));
    expect(summary.bankTotal, closeTo(75.0, 0.001));
    expect(summary.customersReceivable, closeTo(125.0, 0.001));
    expect(summary.suppliersPayable, closeTo(200.0, 0.001));
    expect(summary.todaySales, closeTo(700.0, 0.001));
    expect(summary.todayExpenses, closeTo(50.0, 0.001));
    expect(summary.pendingSyncCount, greaterThan(0));
  });

  test('detailed statement calculates running balances, filters, and share text cleanly', () async {
    final cash = await db.getOrCreateMainCashAccount();
    final sales = await db.getOrCreateSalesAccount();
    final purchases = await db.getOrCreatePurchasesAccount();

    final customerId = await db.createAccount(
      name: 'أبو خالد',
      accountType: AccountTypes.customer,
      phone: '0509988776',
    );
    final supplierId = await db.createAccount(
      name: 'مؤسسة التموين',
      accountType: AccountTypes.supplier,
      phone: '0551122334',
    );

    final now = DateTime(2026, 12, 8, 12, 0);
    final oldDate = DateTime(2026, 11, 1, 10, 0);
    final yesterday = DateTime(2026, 12, 7, 15, 0);

    // Customer movements chronologically: +200 -> +100 (300) -> -120 (180) -> -200 (-20)
    await db.recordCreditSale(
      amount: 200,
      customerAccountId: customerId,
      revenueAccountId: sales.id,
      txDate: oldDate,
      description: 'مقاضي الشهر الماضي',
    );
    await db.recordCreditSale(
      amount: 100,
      customerAccountId: customerId,
      revenueAccountId: sales.id,
      txDate: yesterday,
      description: 'مقاضي أمس',
    );
    await db.recordCustomerPayment(
      amount: 120,
      customerAccountId: customerId,
      cashOrBankAccountId: cash.id,
      txDate: now,
      description: 'دفعة نقدية',
    );

    final custStatement = await db.watchAccountStatement(customerId).first;
    expect(custStatement, isNotNull);
    expect(custStatement!.totalCharges, closeTo(300.0, 0.001));
    expect(custStatement.totalPayments, closeTo(120.0, 0.001));
    expect(custStatement.currentBalance, closeTo(180.0, 0.001));
    expect(
      statementBalanceStatusLabel(
        isCustomer: true,
        balance: custStatement.currentBalance,
      ),
      'باقي عليه لكم',
    );
    expect(custStatement.entriesChronological.length, 3);
    expect(
      custStatement.entriesChronological.map((e) => e.runningBalanceAfter),
      [closeTo(200.0, 0.001), closeTo(300.0, 0.001), closeTo(180.0, 0.001)],
    );

    // Filtering to "payments only" keeps true running balance (180.0)
    final paymentsOnly = filterStatementEntries(
      custStatement.entriesChronological,
      typeFilter: StatementTypeFilter.payments,
      periodFilter: StatementPeriodFilter.today,
      newestFirst: true,
      now: now,
    );
    expect(paymentsOnly.length, 1);
    expect(paymentsOnly.first.runningBalanceAfter, closeTo(180.0, 0.001));

    // Customer overpayment flips status to "له رصيد عندكم"
    expect(
      statementBalanceStatusLabel(isCustomer: true, balance: -20.0),
      'له رصيد عندكم',
    );

    // Supplier movements: +500 (له رصيد عندكم) -> -550 (-50 => باقي لكم عليه)
    await db.recordCreditPurchase(
      amount: 500,
      purchaseAccountId: purchases.id,
      supplierAccountId: supplierId,
      txDate: yesterday,
      description: 'فاتورة مشروبات',
    );
    await db.recordSupplierPayment(
      amount: 550,
      supplierAccountId: supplierId,
      cashOrBankAccountId: cash.id,
      txDate: now,
      description: 'دفعة زيادة',
    );

    final supStatement = await db.getAccountStatement(supplierId);
    expect(supStatement, isNotNull);
    expect(supStatement!.totalCharges, closeTo(500.0, 0.001));
    expect(supStatement.totalPayments, closeTo(550.0, 0.001));
    expect(supStatement.currentBalance, closeTo(-50.0, 0.001));
    expect(
      statementBalanceStatusLabel(
        isCustomer: false,
        balance: supStatement.currentBalance,
      ),
      'باقي لكم عليه',
    );
    expect(
      statementBalanceStatusLabel(isCustomer: false, balance: 500.0),
      'له رصيد عندكم',
    );

    // Verify generated Arabic share text has everyday wording and zero accounting jargon
    final shareText = buildArabicStatementText(custStatement, now: now);
    expect(shareText, contains('أبو خالد'));
    expect(shareText, contains('0509988776'));
    expect(shareText, contains('باقي عليه لكم'));
    expect(shareText, contains('بيع آجل'));
    expect(shareText, contains('سداد من الزبون'));
    expect(shareText, isNot(contains('مدين')));
    expect(shareText, isNot(contains('دائن')));
    expect(shareText, isNot(contains('قيد')));
  });
}
