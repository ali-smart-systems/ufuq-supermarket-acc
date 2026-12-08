import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ufuq_grocery_acc/data/local/database.dart';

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
    // Calling ensureDefaultDataIfEmpty twice must not duplicate accounts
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

    // 1. دخل اليوم (كاش): +500 للدرج
    await db.recordDailySale(
      amount: 500,
      cashOrBankAccountId: cash.id,
      revenueAccountId: sales.id,
    );

    // 2. سجّل دين على زبون: +200 على الزبون
    await db.recordCreditSale(
      amount: 200,
      customerAccountId: customerId,
      revenueAccountId: sales.id,
    );

    // 3. استلمت من زبون 75 إلى البنك: +75 بنك، يتبقى 125 على الزبون
    await db.recordCustomerPayment(
      amount: 75,
      customerAccountId: customerId,
      cashOrBankAccountId: bank.id,
    );

    // 4. اشتريت بضاعة دين للمورد 300: +300 للمورد
    await db.recordCreditPurchase(
      amount: 300,
      purchaseAccountId: purchases.id,
      supplierAccountId: supplierId,
    );

    // 5. سددت للمورد 100 من الدرج: -100 من الدرج، يتبقى 200 للمورد
    await db.recordSupplierPayment(
      amount: 100,
      supplierAccountId: supplierId,
      cashOrBankAccountId: cash.id,
    );

    // 6. صرفت مصروف كهرباء 50 من الدرج: -50 من الدرج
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

    final customerStatement = await db.watchAccountTransactions(customerId).first;
    expect(customerStatement.length, 2);

    final supplierStatement = await db.watchAccountTransactions(supplierId).first;
    expect(supplierStatement.length, 2);

    final summary = await db.watchDashboardSummary().first;
    expect(summary.cashTotal, closeTo(350.0, 0.001));
    expect(summary.bankTotal, closeTo(75.0, 0.001));
    expect(summary.customersReceivable, closeTo(125.0, 0.001));
    expect(summary.suppliersPayable, closeTo(200.0, 0.001));
    expect(summary.todaySales, closeTo(700.0, 0.001));
    expect(summary.todayExpenses, closeTo(50.0, 0.001));
    expect(summary.pendingSyncCount, greaterThan(0));
  });
}
