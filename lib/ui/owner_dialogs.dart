import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' as intl;

import '../data/local/database.dart';
import '../services/sync_service.dart';

String formatMoney(double amount, String symbol) {
  final formatted = intl.NumberFormat('#,##0.00', 'en_US').format(amount);
  return '$formatted $symbol';
}

/// تحويل أي حركة مالية إلى عنوان ووصف بلغة صاحب البقالة اليومية (بدون مدين/دائن)
(String title, String subtitle, IconData icon, Color color) describeMovement(
  TransactionWithAccounts item,
) {
  final tx = item.transaction;
  final note = (tx.description ?? '').trim();

  return switch (tx.txType) {
    TransactionTypes.dailySale => (
        'دخل اليوم (كاش)',
        note.isNotEmpty ? note : 'أُضيف إلى ${item.debitAccountName}',
        Icons.point_of_sale_rounded,
        const Color(0xFF0F766E),
      ),
    TransactionTypes.creditSale => (
        'دين على ${item.debitAccountName}',
        note.isNotEmpty ? note : 'بيع بالدين للزبون',
        Icons.person_add_alt_1_rounded,
        const Color(0xFFD97706),
      ),
    TransactionTypes.customerPay => (
        'استلام من ${item.creditAccountName}',
        'دخل إلى ${item.debitAccountName}${note.isNotEmpty ? ' • $note' : ''}',
        Icons.payments_rounded,
        const Color(0xFF15803D),
      ),
    TransactionTypes.purchaseCash => (
        'شراء بضاعة كاش',
        'دُفع من ${item.creditAccountName}${note.isNotEmpty ? ' • $note' : ''}',
        Icons.shopping_bag_rounded,
        const Color(0xFF1D4ED8),
      ),
    TransactionTypes.purchaseCredit => (
        'بضاعة بالدين من ${item.creditAccountName}',
        note.isNotEmpty ? note : 'فاتورة بضاعة مسجلة للمورد',
        Icons.local_shipping_rounded,
        const Color(0xFFEA580C),
      ),
    TransactionTypes.supplierPay => (
        'سداد للمورد ${item.debitAccountName}',
        'دُفع من ${item.creditAccountName}${note.isNotEmpty ? ' • $note' : ''}',
        Icons.send_rounded,
        const Color(0xFFDC2626),
      ),
    TransactionTypes.expense => (
        note.isNotEmpty ? 'مصروف: $note' : 'مصروف يومي',
        'دُفع من ${item.creditAccountName}',
        Icons.receipt_long_rounded,
        const Color(0xFF9333EA),
      ),
    TransactionTypes.transfer => (
        'تحويل إلى ${item.debitAccountName}',
        'من ${item.creditAccountName}${note.isNotEmpty ? ' • $note' : ''}',
        Icons.swap_horiz_rounded,
        Colors.blueGrey,
      ),
    TransactionTypes.ownerDraw => (
        'سحب شخصي للمالك',
        'من ${item.creditAccountName}${note.isNotEmpty ? ' • $note' : ''}',
        Icons.account_circle_outlined,
        Colors.brown,
      ),
    _ => (
        TransactionTypes.labelAr(tx.txType),
        note,
        Icons.receipt_outlined,
        Colors.teal,
      ),
  };
}

// ============================================================================
// 1. نافذة "دخل اليوم (كاش)" — المبلغ + ملاحظة اختيارية فقط (يُضاف للدرج تلقائياً)
// ============================================================================

class DailyCashSaleDialog extends StatefulWidget {
  const DailyCashSaleDialog({super.key, required this.db});

  final AppDatabase db;

  @override
  State<DailyCashSaleDialog> createState() => _DailyCashSaleDialogState();
}

class _DailyCashSaleDialogState extends State<DailyCashSaleDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amountCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _amountCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final amount = double.parse(_amountCtrl.text.trim());
      final cash = await widget.db.getOrCreateMainCashAccount();
      final sales = await widget.db.getOrCreateSalesAccount();
      await widget.db.recordDailySale(
        amount: amount,
        cashOrBankAccountId: cash.id,
        revenueAccountId: sales.id,
        description: _noteCtrl.text.trim().isEmpty
            ? 'دخل اليوم (كاش)'
            : _noteCtrl.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() => _error = 'تعذر الحفظ: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.point_of_sale_rounded, color: Color(0xFF0F766E)),
          SizedBox(width: 8),
          Text('دخل اليوم (كاش)'),
        ],
      ),
      content: SizedBox(
        width: 400,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'سيُضاف المبلغ مباشرة إلى الفلوس في الدرج الرئيسي.',
                style: TextStyle(color: Colors.grey.shade700, fontSize: 13),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _amountCtrl,
                autofocus: true,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'المبلغ',
                  hintText: 'مثال: 450',
                  prefixIcon: Icon(Icons.payments_outlined),
                ),
                validator: _validateAmount,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _noteCtrl,
                decoration: const InputDecoration(
                  labelText: 'ملاحظة اختيارية',
                  hintText: 'مثال: مبيعات الفترة الصباحية',
                  prefixIcon: Icon(Icons.notes_rounded),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: TextStyle(color: Colors.red.shade700)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('إلغاء'),
        ),
        FilledButton.icon(
          onPressed: _saving ? null : _save,
          icon: const Icon(Icons.check_rounded),
          label: Text(_saving ? 'جاري الحفظ...' : 'إضافة للدرج'),
        ),
      ],
    );
  }
}

// ============================================================================
// نافذة سريعة لإضافة زبون جديد أو مورد جديد (الاسم + رقم الجوال فقط)
// ============================================================================

class QuickPersonDialog extends StatefulWidget {
  const QuickPersonDialog({
    super.key,
    required this.db,
    required this.accountType,
  });

  final AppDatabase db;
  final String accountType; // AccountTypes.customer or AccountTypes.supplier

  @override
  State<QuickPersonDialog> createState() => _QuickPersonDialogState();
}

class _QuickPersonDialogState extends State<QuickPersonDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  bool _saving = false;

  bool get _isCustomer => widget.accountType == AccountTypes.customer;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      final id = await widget.db.createAccount(
        name: _nameCtrl.text,
        accountType: widget.accountType,
        phone: _phoneCtrl.text,
      );
      if (mounted) Navigator.pop(context, id);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_isCustomer ? 'إضافة زبون جديد' : 'إضافة مورد جديد'),
      content: SizedBox(
        width: 380,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _nameCtrl,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: _isCustomer ? 'اسم الزبون' : 'اسم المورد',
                  hintText: _isCustomer ? 'مثال: أبو محمد' : 'مثال: شركة الألبان',
                  prefixIcon: const Icon(Icons.person_outline_rounded),
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'يرجى كتابة الاسم'
                    : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _phoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  labelText: 'رقم الجوال (اختياري)',
                  hintText: '05xxxxxxxx',
                  prefixIcon: Icon(Icons.phone_outlined),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'جاري الحفظ...' : 'حفظ'),
        ),
      ],
    );
  }
}

// ============================================================================
// 2. نافذة "سجّل دين على زبون"
// ============================================================================

class RecordCustomerDebtDialog extends StatefulWidget {
  const RecordCustomerDebtDialog({
    super.key,
    required this.db,
    this.initialCustomerId,
  });

  final AppDatabase db;
  final String? initialCustomerId;

  @override
  State<RecordCustomerDebtDialog> createState() =>
      _RecordCustomerDebtDialogState();
}

class _RecordCustomerDebtDialogState extends State<RecordCustomerDebtDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amountCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  String? _selectedCustomerId;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _selectedCustomerId = widget.initialCustomerId;
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _addQuickCustomer() async {
    final newId = await showDialog<String>(
      context: context,
      builder: (_) => QuickPersonDialog(
        db: widget.db,
        accountType: AccountTypes.customer,
      ),
    );
    if (newId != null && mounted) {
      setState(() => _selectedCustomerId = newId);
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_selectedCustomerId == null) {
      setState(() => _error = 'يرجى اختيار الزبون أو إضافة زبون جديد.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final amount = double.parse(_amountCtrl.text.trim());
      final sales = await widget.db.getOrCreateSalesAccount();
      await widget.db.recordCreditSale(
        amount: amount,
        customerAccountId: _selectedCustomerId!,
        revenueAccountId: sales.id,
        description: _noteCtrl.text.trim().isEmpty
            ? 'أغراض بالدين'
            : _noteCtrl.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() => _error = 'تعذر الحفظ: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.post_add_rounded, color: Color(0xFFD97706)),
          SizedBox(width: 8),
          Text('سجّل دين على زبون'),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: StreamBuilder<List<AccountBalance>>(
          stream: widget.db
              .watchAccountBalances(accountType: AccountTypes.customer),
          builder: (context, snapshot) {
            final customers = snapshot.data ?? const [];
            if (_selectedCustomerId != null &&
                !customers.any((c) => c.account.id == _selectedCustomerId)) {
              _selectedCustomerId = null;
            }
            if (_selectedCustomerId == null && customers.isNotEmpty) {
              _selectedCustomerId = customers.first.account.id;
            }

            return SingleChildScrollView(
              child: Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: _selectedCustomerId,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'اختر الزبون',
                              prefixIcon: Icon(Icons.person_outline_rounded),
                            ),
                            items: customers
                                .map(
                                  (c) => DropdownMenuItem(
                                    value: c.account.id,
                                    child: Text(
                                      c.balanceInAccountCurrency > 0
                                          ? '${c.account.name} (عليه ${c.balanceInAccountCurrency.toStringAsFixed(0)} ${c.account.currencyCode})'
                                          : c.account.name,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (v) =>
                                setState(() => _selectedCustomerId = v),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: _addQuickCustomer,
                        icon: const Icon(Icons.person_add_alt_1_rounded),
                        label: const Text('+ زبون جديد'),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: _amountCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'مبلغ الدين',
                        hintText: 'مثال: 75',
                        prefixIcon: Icon(Icons.payments_outlined),
                      ),
                      validator: _validateAmount,
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _noteCtrl,
                      decoration: const InputDecoration(
                        labelText: 'ملاحظة اختيارية',
                        hintText: 'مثال: مقاضي للبيت',
                        prefixIcon: Icon(Icons.notes_rounded),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _error!,
                        style: TextStyle(color: Colors.red.shade700),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'جاري الحفظ...' : 'تسجيل الدين'),
        ),
      ],
    );
  }
}

// ============================================================================
// 3. نافذة "استلمت من زبون" — يظهر دينه الحالي أمام اسمه + أين دخل المبلغ (الدرج / البنك)
// ============================================================================

class ReceiveFromCustomerDialog extends StatefulWidget {
  const ReceiveFromCustomerDialog({
    super.key,
    required this.db,
    this.initialCustomerId,
  });

  final AppDatabase db;
  final String? initialCustomerId;

  @override
  State<ReceiveFromCustomerDialog> createState() =>
      _ReceiveFromCustomerDialogState();
}

class _ReceiveFromCustomerDialogState extends State<ReceiveFromCustomerDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amountCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  String? _selectedCustomerId;
  bool _toBank = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _selectedCustomerId = widget.initialCustomerId;
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_selectedCustomerId == null) {
      setState(() => _error = 'يرجى اختيار الزبون أولاً.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final amount = double.parse(_amountCtrl.text.trim());
      final target = _toBank
          ? await widget.db.getOrCreateMainBankAccount()
          : await widget.db.getOrCreateMainCashAccount();
      await widget.db.recordCustomerPayment(
        amount: amount,
        customerAccountId: _selectedCustomerId!,
        cashOrBankAccountId: target.id,
        description: _noteCtrl.text.trim().isEmpty
            ? 'سداد من الزبون'
            : _noteCtrl.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() => _error = 'تعذر الحفظ: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.payments_rounded, color: Color(0xFF15803D)),
          SizedBox(width: 8),
          Text('استلمت من زبون'),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: StreamBuilder<List<AccountBalance>>(
          stream: widget.db
              .watchAccountBalances(accountType: AccountTypes.customer),
          builder: (context, snapshot) {
            final customers = snapshot.data ?? const [];
            if (_selectedCustomerId != null &&
                !customers.any((c) => c.account.id == _selectedCustomerId)) {
              _selectedCustomerId = null;
            }
            if (_selectedCustomerId == null && customers.isNotEmpty) {
              // يفضّل عرض أول زبون عليه دين
              final withDebt = customers
                  .where((c) => c.balanceInAccountCurrency > 0)
                  .firstOrNull;
              _selectedCustomerId =
                  (withDebt ?? customers.first).account.id;
            }

            final selectedEntry = customers
                .where((c) => c.account.id == _selectedCustomerId)
                .firstOrNull;

            return SingleChildScrollView(
              child: Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (customers.isEmpty)
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Text(
                          'لا يوجد زبائن مسجلون بعد. أضف زبوناً من شاشة "الزبائن" أو من زر "سجّل دين على زبون".',
                        ),
                      )
                    else ...[
                      DropdownButtonFormField<String>(
                        initialValue: _selectedCustomerId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'اختر الزبون (يظهر دينه الحالي)',
                          prefixIcon: Icon(Icons.person_outline_rounded),
                        ),
                        items: customers
                            .map(
                              (c) => DropdownMenuItem(
                                value: c.account.id,
                                child: Text(
                                  '${c.account.name}  —  عليه ${c.balanceInAccountCurrency.toStringAsFixed(2)} ${c.account.currencyCode}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (v) =>
                            setState(() => _selectedCustomerId = v),
                      ),
                      if (selectedEntry != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.amber.shade50,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: Colors.amber.shade200),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('الدين الحالي على الزبون:'),
                              Text(
                                '${selectedEntry.balanceInAccountCurrency.toStringAsFixed(2)} ${selectedEntry.account.currencyCode}',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.amber.shade900,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _amountCtrl,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'المبلغ المستلم',
                        hintText: 'مثال: 100',
                        prefixIcon: Icon(Icons.attach_money_rounded),
                      ),
                      validator: _validateAmount,
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'أين دخل المبلغ؟',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(
                          value: false,
                          icon: Icon(Icons.point_of_sale_outlined),
                          label: Text('الدرج (كاش)'),
                        ),
                        ButtonSegment(
                          value: true,
                          icon: Icon(Icons.account_balance_outlined),
                          label: Text('البنك / تحويل'),
                        ),
                      ],
                      selected: {_toBank},
                      onSelectionChanged: (s) =>
                          setState(() => _toBank = s.first),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _noteCtrl,
                      decoration: const InputDecoration(
                        labelText: 'ملاحظة اختيارية',
                        prefixIcon: Icon(Icons.notes_rounded),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _error!,
                        style: TextStyle(color: Colors.red.shade700),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'جاري الحفظ...' : 'تأكيد الاستلام'),
        ),
      ],
    );
  }
}

// ============================================================================
// 4. نافذة "اشتريت بضاعة" — كاش من الدرج أو دين للمورد
// ============================================================================

class BuyGoodsDialog extends StatefulWidget {
  const BuyGoodsDialog({
    super.key,
    required this.db,
    this.initialOnCredit = false,
    this.initialSupplierId,
  });

  final AppDatabase db;
  final bool initialOnCredit;
  final String? initialSupplierId;

  @override
  State<BuyGoodsDialog> createState() => _BuyGoodsDialogState();
}

class _BuyGoodsDialogState extends State<BuyGoodsDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amountCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();

  late bool _onCredit;
  String? _selectedSupplierId;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _onCredit = widget.initialOnCredit;
    _selectedSupplierId = widget.initialSupplierId;
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _addQuickSupplier() async {
    final newId = await showDialog<String>(
      context: context,
      builder: (_) => QuickPersonDialog(
        db: widget.db,
        accountType: AccountTypes.supplier,
      ),
    );
    if (newId != null && mounted) {
      setState(() => _selectedSupplierId = newId);
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_onCredit && _selectedSupplierId == null) {
      setState(() => _error = 'يرجى اختيار المورد أو إضافة مورد جديد.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final amount = double.parse(_amountCtrl.text.trim());
      final purchases = await widget.db.getOrCreatePurchasesAccount();
      final desc = _noteCtrl.text.trim().isEmpty
          ? 'شراء بضاعة للبقالة'
          : _noteCtrl.text.trim();

      if (_onCredit) {
        await widget.db.recordCreditPurchase(
          amount: amount,
          purchaseAccountId: purchases.id,
          supplierAccountId: _selectedSupplierId!,
          description: desc,
        );
      } else {
        final cash = await widget.db.getOrCreateMainCashAccount();
        await widget.db.recordCashPurchase(
          amount: amount,
          purchaseAccountId: purchases.id,
          cashOrBankAccountId: cash.id,
          description: desc,
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() => _error = 'تعذر الحفظ: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.shopping_bag_rounded, color: Color(0xFF1D4ED8)),
          SizedBox(width: 8),
          Text('اشتريت بضاعة'),
        ],
      ),
      content: SizedBox(
        width: 430,
        child: StreamBuilder<List<AccountBalance>>(
          stream: widget.db
              .watchAccountBalances(accountType: AccountTypes.supplier),
          builder: (context, snapshot) {
            final suppliers = snapshot.data ?? const [];
            if (_selectedSupplierId != null &&
                !suppliers.any((s) => s.account.id == _selectedSupplierId)) {
              _selectedSupplierId = null;
            }
            if (_selectedSupplierId == null && suppliers.isNotEmpty) {
              _selectedSupplierId = suppliers.first.account.id;
            }

            return SingleChildScrollView(
              child: Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextFormField(
                      controller: _amountCtrl,
                      autofocus: true,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'مبلغ البضاعة',
                        hintText: 'مثال: 600',
                        prefixIcon: Icon(Icons.payments_outlined),
                      ),
                      validator: _validateAmount,
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'طريقة الشراء:',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 8),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(
                          value: false,
                          icon: Icon(Icons.point_of_sale_outlined),
                          label: Text('دفعت كاش من الدرج'),
                        ),
                        ButtonSegment(
                          value: true,
                          icon: Icon(Icons.local_shipping_outlined),
                          label: Text('دين للمورد'),
                        ),
                      ],
                      selected: {_onCredit},
                      onSelectionChanged: (s) =>
                          setState(() => _onCredit = s.first),
                    ),
                    if (_onCredit) ...[
                      const SizedBox(height: 14),
                      DropdownButtonFormField<String>(
                        initialValue: _selectedSupplierId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'اختر المورد',
                          prefixIcon: Icon(Icons.local_shipping_outlined),
                        ),
                        items: suppliers
                            .map(
                              (s) => DropdownMenuItem(
                                value: s.account.id,
                                child: Text(
                                  s.balanceInAccountCurrency > 0
                                      ? '${s.account.name} (له ${s.balanceInAccountCurrency.toStringAsFixed(0)} ${s.account.currencyCode})'
                                      : s.account.name,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            )
                            .toList(),
                        onChanged: (v) =>
                            setState(() => _selectedSupplierId = v),
                      ),
                      const SizedBox(height: 6),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: _addQuickSupplier,
                          icon: const Icon(Icons.add_business_rounded),
                          label: const Text('+ مورد جديد'),
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    TextFormField(
                      controller: _noteCtrl,
                      decoration: const InputDecoration(
                        labelText: 'تفاصيل البضاعة (اختياري)',
                        hintText: 'مثال: مشروبات وخبز وألبان',
                        prefixIcon: Icon(Icons.notes_rounded),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        _error!,
                        style: TextStyle(color: Colors.red.shade700),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'جاري الحفظ...' : 'حفظ الشراء'),
        ),
      ],
    );
  }
}

// ============================================================================
// نافذة "سددت لمورد" (مباشرة من بطاقة المورد)
// ============================================================================

class PaySupplierDialog extends StatefulWidget {
  const PaySupplierDialog({
    super.key,
    required this.db,
    required this.supplierBalance,
  });

  final AppDatabase db;
  final AccountBalance supplierBalance;

  @override
  State<PaySupplierDialog> createState() => _PaySupplierDialogState();
}

class _PaySupplierDialogState extends State<PaySupplierDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amountCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  bool _fromBank = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _amountCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final amount = double.parse(_amountCtrl.text.trim());
      final source = _fromBank
          ? await widget.db.getOrCreateMainBankAccount()
          : await widget.db.getOrCreateMainCashAccount();
      await widget.db.recordSupplierPayment(
        amount: amount,
        supplierAccountId: widget.supplierBalance.account.id,
        cashOrBankAccountId: source.id,
        description: _noteCtrl.text.trim().isEmpty
            ? 'سداد للمورد ${widget.supplierBalance.account.name}'
            : _noteCtrl.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() => _error = 'تعذر الحفظ: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final supplier = widget.supplierBalance.account;
    final remaining = widget.supplierBalance.balanceInAccountCurrency;

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.send_rounded, color: Color(0xFFDC2626)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'سداد للمورد: ${supplier.name}',
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 400,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.red.shade50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.red.shade200),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('المتبقي للمورد عليك:'),
                    Text(
                      '${remaining.toStringAsFixed(2)} ${supplier.currencyCode}',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Colors.red.shade800,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _amountCtrl,
                autofocus: true,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'المبلغ المدفوع',
                  prefixIcon: Icon(Icons.payments_outlined),
                ),
                validator: _validateAmount,
              ),
              const SizedBox(height: 14),
              const Text(
                'من أين دفعت؟',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(
                    value: false,
                    icon: Icon(Icons.point_of_sale_outlined),
                    label: Text('الدرج (كاش)'),
                  ),
                  ButtonSegment(
                    value: true,
                    icon: Icon(Icons.account_balance_outlined),
                    label: Text('البنك / تحويل'),
                  ),
                ],
                selected: {_fromBank},
                onSelectionChanged: (s) => setState(() => _fromBank = s.first),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _noteCtrl,
                decoration: const InputDecoration(
                  labelText: 'ملاحظة اختيارية',
                  prefixIcon: Icon(Icons.notes_rounded),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: TextStyle(color: Colors.red.shade700)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'جاري الحفظ...' : 'تأكيد السداد'),
        ),
      ],
    );
  }
}

// ============================================================================
// 5. نافذة "صرفت مصروف" — المبلغ + السبب (كهرباء، إيجار، أكياس، نقل، أخرى)
// ============================================================================

class RecordExpenseDialog extends StatefulWidget {
  const RecordExpenseDialog({super.key, required this.db});

  final AppDatabase db;

  @override
  State<RecordExpenseDialog> createState() => _RecordExpenseDialogState();
}

class _RecordExpenseDialogState extends State<RecordExpenseDialog> {
  static const _reasons = ['كهرباء', 'إيجار', 'أكياس', 'نقل', 'أخرى'];

  final _formKey = GlobalKey<FormState>();
  final _amountCtrl = TextEditingController();
  final _customReasonCtrl = TextEditingController();

  String _selectedReason = _reasons.first;
  bool _fromBank = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _amountCtrl.dispose();
    _customReasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    final custom = _customReasonCtrl.text.trim();
    if (_selectedReason == 'أخرى' && custom.isEmpty) {
      setState(() => _error = 'يرجى كتابة سبب المصروف.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final amount = double.parse(_amountCtrl.text.trim());
      final expensesAcc = await widget.db.getOrCreateExpensesAccount();
      final source = _fromBank
          ? await widget.db.getOrCreateMainBankAccount()
          : await widget.db.getOrCreateMainCashAccount();

      final reasonText = _selectedReason == 'أخرى'
          ? custom
          : (custom.isEmpty ? _selectedReason : '$_selectedReason - $custom');

      await widget.db.recordExpense(
        amount: amount,
        expenseAccountId: expensesAcc.id,
        cashOrBankAccountId: source.id,
        description: reasonText,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() => _error = 'تعذر الحفظ: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.receipt_long_rounded, color: Color(0xFF9333EA)),
          SizedBox(width: 8),
          Text('صرفت مصروف'),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _amountCtrl,
                  autofocus: true,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'المبلغ المصروف',
                    hintText: 'مثال: 50',
                    prefixIcon: Icon(Icons.payments_outlined),
                  ),
                  validator: _validateAmount,
                ),
                const SizedBox(height: 14),
                const Text(
                  'سبب المصروف:',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _reasons
                      .map(
                        (r) => ChoiceChip(
                          label: Text(r),
                          selected: _selectedReason == r,
                          onSelected: (_) =>
                              setState(() => _selectedReason = r),
                        ),
                      )
                      .toList(),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _customReasonCtrl,
                  decoration: InputDecoration(
                    labelText: _selectedReason == 'أخرى'
                        ? 'اكتب سبب المصروف'
                        : 'تفصيل إضافي (اختياري)',
                    hintText: 'مثال: فاتورة شهر ديسمبر',
                    prefixIcon: const Icon(Icons.edit_note_rounded),
                  ),
                ),
                const SizedBox(height: 14),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(
                      value: false,
                      icon: Icon(Icons.point_of_sale_outlined),
                      label: Text('من الدرج (كاش)'),
                    ),
                    ButtonSegment(
                      value: true,
                      icon: Icon(Icons.account_balance_outlined),
                      label: Text('من البنك / تحويل'),
                    ),
                  ],
                  selected: {_fromBank},
                  onSelectionChanged: (s) =>
                      setState(() => _fromBank = s.first),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(_error!, style: TextStyle(color: Colors.red.shade700)),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context, false),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'جاري الحفظ...' : 'حفظ المصروف'),
        ),
      ],
    );
  }
}

// ============================================================================
// كشف حركة مبسط لزبون أو مورد عند الضغط على بطاقته
// ============================================================================

class PersonStatementSheet extends StatelessWidget {
  const PersonStatementSheet({
    super.key,
    required this.db,
    required this.entry,
    required this.onPrimaryAction,
    required this.onSecondaryAction,
  });

  final AppDatabase db;
  final AccountBalance entry;
  final VoidCallback onPrimaryAction;
  final VoidCallback onSecondaryAction;

  bool get _isCustomer => entry.account.accountType == AccountTypes.customer;

  @override
  Widget build(BuildContext context) {
    final acc = entry.account;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.45,
      maxChildSize: 0.92,
      builder: (context, scrollController) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade300,
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  CircleAvatar(
                    radius: 22,
                    backgroundColor: _isCustomer
                        ? Colors.amber.shade100
                        : Colors.red.shade100,
                    child: Icon(
                      _isCustomer
                          ? Icons.person_rounded
                          : Icons.local_shipping_rounded,
                      color: _isCustomer
                          ? Colors.amber.shade900
                          : Colors.red.shade800,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          acc.name,
                          style: Theme.of(context)
                              .textTheme
                              .titleLarge
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        if (acc.phone != null && acc.phone!.isNotEmpty)
                          Text(
                            acc.phone!,
                            style: TextStyle(color: Colors.grey.shade600),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              StreamBuilder<double>(
                stream: db.watchAccountBalance(acc.id),
                initialData: entry.balanceInAccountCurrency,
                builder: (context, balSnap) {
                  final balance = balSnap.data ?? 0.0;
                  return Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: _isCustomer
                          ? Colors.amber.shade50
                          : Colors.red.shade50,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: _isCustomer
                            ? Colors.amber.shade200
                            : Colors.red.shade200,
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _isCustomer
                              ? 'إجمالي المتبقي على الزبون:'
                              : 'إجمالي المتبقي للمورد عليك:',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          '${balance.toStringAsFixed(2)} ${acc.currencyCode}',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: _isCustomer
                                ? Colors.amber.shade900
                                : Colors.red.shade800,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () {
                        Navigator.pop(context);
                        onPrimaryAction();
                      },
                      icon: Icon(
                        _isCustomer
                            ? Icons.post_add_rounded
                            : Icons.shopping_bag_outlined,
                      ),
                      label: Text(
                        _isCustomer ? 'سجّل عليه دين' : 'سجّل له فاتورة',
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: () {
                        Navigator.pop(context);
                        onSecondaryAction();
                      },
                      icon: Icon(
                        _isCustomer
                            ? Icons.payments_rounded
                            : Icons.send_rounded,
                      ),
                      label: Text(_isCustomer ? 'استلمت منه' : 'سددت له'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                'كشف الحركة المبسط',
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: StreamBuilder<List<TransactionWithAccounts>>(
                  stream: db.watchAccountTransactions(acc.id),
                  builder: (context, txSnap) {
                    final list = txSnap.data ?? const [];
                    if (list.isEmpty) {
                      return Center(
                        child: Text(
                          'لا توجد حركات مسجلة لهذا ${_isCustomer ? 'الزبون' : 'المورد'} بعد.',
                          style: TextStyle(color: Colors.grey.shade600),
                        ),
                      );
                    }
                    return ListView.separated(
                      controller: scrollController,
                      itemCount: list.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final item = list[index];
                        final tx = item.transaction;
                        final isIncrease = _isCustomer
                            ? tx.debitAccountId == acc.id
                            : tx.creditAccountId == acc.id;

                        final label = _isCustomer
                            ? (isIncrease ? 'دين جديد عليه' : 'استلام دفعة منه')
                            : (isIncrease
                                ? 'فاتورة بضاعة (دين له)'
                                : 'سداد دفعة له');
                        final amountColor = isIncrease
                            ? Colors.orange.shade800
                            : Colors.green.shade700;
                        final sign = isIncrease ? '+' : '-';
                        final dateStr = intl.DateFormat('yyyy/MM/dd - HH:mm')
                            .format(tx.txDate.toLocal());

                        return ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 4,
                          ),
                          leading: CircleAvatar(
                            backgroundColor:
                                amountColor.withValues(alpha: 0.12),
                            child: Icon(
                              isIncrease
                                  ? Icons.arrow_upward_rounded
                                  : Icons.arrow_downward_rounded,
                              color: amountColor,
                              size: 18,
                            ),
                          ),
                          title: Text(
                            label,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (tx.description != null &&
                                  tx.description!.isNotEmpty)
                                Text(tx.description!),
                              Text(
                                dateStr,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey.shade600,
                                ),
                              ),
                            ],
                          ),
                          trailing: Text(
                            '$sign${tx.amount.toStringAsFixed(2)} ${tx.currencyCode}',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: amountColor,
                              fontSize: 15,
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

// ============================================================================
// نافذة حالة المزامنة وعرض السبب الحقيقي لأي خطأ من Supabase
// ============================================================================

class SyncStatusDialog extends StatelessWidget {
  const SyncStatusDialog({
    super.key,
    required this.db,
    required this.syncService,
    required this.userEmail,
    required this.onSignOut,
  });

  final AppDatabase db;
  final SyncService syncService;
  final String userEmail;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: syncService,
      builder: (context, _) {
        final state = syncService.state;
        final lastSyncText = state.lastSyncedAt == null
            ? 'لم تتم مزامنة ناجحة بعد'
            : intl.DateFormat('yyyy/MM/dd - HH:mm:ss')
                .format(state.lastSyncedAt!);

        return AlertDialog(
          title: Row(
            children: [
              Icon(
                state.status == SyncStatus.error
                    ? Icons.sync_problem_rounded
                    : (state.isOnline
                        ? Icons.cloud_sync_rounded
                        : Icons.cloud_off_rounded),
                color: state.status == SyncStatus.error
                    ? Colors.red.shade700
                    : Colors.teal.shade700,
              ),
              const SizedBox(width: 8),
              const Text('حالة المزامنة والحساب'),
            ],
          ),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _InfoRow(label: 'حساب المالك:', value: userEmail),
                  const SizedBox(height: 6),
                  _InfoRow(
                    label: 'الاتصال بالإنترنت:',
                    value: state.isOnline
                        ? 'متصل'
                        : 'غير متصل (الحفظ محلياً يعمل بشكل طبيعي)',
                  ),
                  const SizedBox(height: 6),
                  _InfoRow(label: 'آخر مزامنة ناجحة:', value: lastSyncText),
                  const SizedBox(height: 6),
                  StreamBuilder<int>(
                    stream: db.watchPendingSyncCount(),
                    builder: (context, snap) => _InfoRow(
                      label: 'عمليات بانتظار الرفع:',
                      value: '${snap.data ?? 0}',
                    ),
                  ),
                  if (state.lastError != null) ...[
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.red.shade50,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.red.shade300),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.error_outline_rounded,
                                color: Colors.red.shade800,
                                size: 20,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'سبب تعذر المزامنة:',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.red.shade900,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          SelectableText(
                            state.lastError!,
                            style: TextStyle(
                              color: Colors.red.shade900,
                              fontSize: 13.5,
                            ),
                          ),
                          if (state.lastErrorDetails != null &&
                              state.lastErrorDetails!.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: Colors.red.shade200),
                              ),
                              child: SelectableText(
                                state.lastErrorDetails!,
                                textDirection: TextDirection.ltr,
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                onPressed: () {
                                  Clipboard.setData(
                                    ClipboardData(
                                      text:
                                          '${state.lastError}\n\n${state.lastErrorDetails}',
                                    ),
                                  );
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('تم نسخ رسالة الخطأ'),
                                      behavior: SnackBarBehavior.floating,
                                    ),
                                  );
                                },
                                icon: const Icon(Icons.copy_rounded, size: 16),
                                label: const Text('نسخ تفاصيل الخطأ'),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () {
                Navigator.pop(context);
                onSignOut();
              },
              style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
              icon: const Icon(Icons.logout_rounded, size: 18),
              label: const Text('خروج'),
            ),
            OutlinedButton.icon(
              onPressed: state.status == SyncStatus.syncing
                  ? null
                  : () => syncService.syncNow(fullPull: true),
              icon: const Icon(Icons.cloud_download_outlined, size: 18),
              label: const Text('سحب الكل'),
            ),
            FilledButton.icon(
              onPressed: state.status == SyncStatus.syncing
                  ? null
                  : () => syncService.syncNow(),
              icon: state.status == SyncStatus.syncing
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.sync_rounded, size: 18),
              label: Text(
                state.status == SyncStatus.syncing
                    ? 'جاري المزامنة...'
                    : 'مزامنة الآن',
              ),
            ),
          ],
        );
      },
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            color: Colors.grey.shade700,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 6),
        Expanded(child: Text(value)),
      ],
    );
  }
}

String? _validateAmount(String? value) {
  final parsed = double.tryParse((value ?? '').trim());
  if (parsed == null || parsed <= 0) {
    return 'يرجى إدخال مبلغ صحيح أكبر من صفر';
  }
  return null;
}
