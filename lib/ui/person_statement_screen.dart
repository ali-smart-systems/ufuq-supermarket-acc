import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' as intl;
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/local/database.dart';
import '../services/sync_service.dart';
import 'owner_dialogs.dart';

enum StatementTypeFilter {
  all,
  charges,
  payments,
}

enum StatementPeriodFilter {
  all,
  today,
  thisWeek,
  thisMonth,
}

/// وصف حالة الرصيد بلغة يومية واضحة لصاحب البقالة (بدون مصطلحات محاسبية)
String statementBalanceStatusLabel({
  required bool isCustomer,
  required double balance,
}) {
  if (balance.abs() < 0.005) {
    return 'الحساب مسدّد بالكامل';
  }
  if (isCustomer) {
    return balance > 0 ? 'باقي عليه لكم' : 'له رصيد عندكم';
  } else {
    return balance > 0 ? 'له رصيد عندكم' : 'باقي لكم عليه';
  }
}

/// تسمية نوع الحركة بلغة يومية واضحة داخل كشف الحساب
String statementMovementTypeLabel({
  required StatementEntry entry,
  required bool isCustomer,
}) {
  final txType = entry.movement.transaction.txType;
  return switch (txType) {
    TransactionTypes.creditSale => 'بيع آجل',
    TransactionTypes.customerPay => 'سداد من الزبون',
    TransactionTypes.purchaseCredit => 'شراء بالآجل',
    TransactionTypes.supplierPay => 'سداد للمورد',
    _ => isCustomer
        ? (entry.isCharge ? 'بيع آجل' : 'سداد من الزبون')
        : (entry.isCharge ? 'شراء بالآجل' : 'سداد للمورد'),
  };
}

/// بناء نص كشف حساب منظم باللغة العربية للمشاركة أو النسخ (يعمل بدون إنترنت)
String buildArabicStatementText(
  AccountStatementData data, {
  List<StatementEntry>? entriesToInclude,
  String? filterDescription,
  DateTime? now,
  int maxMovements = 25,
}) {
  final acc = data.account;
  final isCustomer = acc.accountType == AccountTypes.customer;
  final symbol = data.currencySymbol;
  final generatedAt = now ?? DateTime.now();
  final dateHeader = intl.DateFormat('yyyy/MM/dd - HH:mm').format(generatedAt);

  final statusLabel = statementBalanceStatusLabel(
    isCustomer: isCustomer,
    balance: data.currentBalance,
  );
  final chargesLabel = isCustomer ? 'إجمالي الديون' : 'إجمالي الفواتير';
  final paymentsLabel = isCustomer ? 'إجمالي التحصيلات' : 'إجمالي المدفوعات';

  final sourceEntries = entriesToInclude ?? data.entriesChronological.reversed.toList();
  final displayEntries = sourceEntries.take(maxMovements).toList();

  final buffer = StringBuffer()
    ..writeln('كشف حساب ${isCustomer ? 'الزبون' : 'المورد'}: ${acc.name}');

  if (acc.phone != null && acc.phone!.trim().isNotEmpty) {
    buffer.writeln('رقم الجوال: ${acc.phone!.trim()}');
  }
  buffer
    ..writeln('تاريخ الكشف: $dateHeader')
    ..writeln('────────────────────────')
    ..writeln(
      'الرصيد الحالي: ${formatMoney(data.currentBalance.abs(), symbol)} ($statusLabel)',
    )
    ..writeln('• $chargesLabel: ${formatMoney(data.totalCharges, symbol)}')
    ..writeln('• $paymentsLabel: ${formatMoney(data.totalPayments, symbol)}');

  if (filterDescription != null && filterDescription.isNotEmpty) {
    buffer.writeln('• التصفية: $filterDescription');
  }

  buffer.writeln('────────────────────────');

  if (displayEntries.isEmpty) {
    buffer.writeln('لا توجد حركات مسجلة ضمن الفترة المحددة.');
  } else {
    buffer.writeln('آخر الحركات (${displayEntries.length}):');
    for (var i = 0; i < displayEntries.length; i++) {
      final entry = displayEntries[i];
      final tx = entry.movement.transaction;
      final dateStr =
          intl.DateFormat('yyyy/MM/dd HH:mm').format(tx.txDate.toLocal());
      final typeLabel = statementMovementTypeLabel(
        entry: entry,
        isCustomer: isCustomer,
      );
      final sign = entry.isCharge ? '+' : '-';
      final amountStr =
          '$sign${formatMoney(entry.amountInAccountCurrency, symbol)}';
      final runningStatus = statementBalanceStatusLabel(
        isCustomer: isCustomer,
        balance: entry.runningBalanceAfter,
      );
      final runningStr =
          '${formatMoney(entry.runningBalanceAfter.abs(), symbol)} ($runningStatus)';

      buffer.writeln('${i + 1}) $dateStr | $typeLabel: $amountStr');
      buffer.writeln('   الرصيد بعد الحركة: $runningStr');
      final note = (tx.description ?? '').trim();
      if (note.isNotEmpty) {
        buffer.writeln('   ملاحظة: $note');
      }
    }
    if (sourceEntries.length > displayEntries.length) {
      buffer.writeln(
        '... وعدد ${sourceEntries.length - displayEntries.length} حركات أقدم.',
      );
    }
  }

  buffer
    ..writeln('────────────────────────')
    ..write('حساب بقالتي');

  return buffer.toString();
}

/// تصفية قائمة الحركات حسب النوع والفترة الزمنية مع الحفاظ على الرصيد التراكمي الأصلي
List<StatementEntry> filterStatementEntries(
  List<StatementEntry> chronologicalEntries, {
  required StatementTypeFilter typeFilter,
  required StatementPeriodFilter periodFilter,
  required bool newestFirst,
  DateTime? now,
}) {
  final current = now ?? DateTime.now();
  final startOfToday = DateTime(current.year, current.month, current.day);
  final daysSinceSaturday = (current.weekday + 1) % 7;
  final startOfWeek = startOfToday.subtract(Duration(days: daysSinceSaturday));
  final startOfMonth = DateTime(current.year, current.month, 1);

  final filtered = chronologicalEntries.where((entry) {
    final matchesType = switch (typeFilter) {
      StatementTypeFilter.all => true,
      StatementTypeFilter.charges => entry.isCharge,
      StatementTypeFilter.payments => !entry.isCharge,
    };
    if (!matchesType) return false;

    final localDate = entry.movement.transaction.txDate.toLocal();
    return switch (periodFilter) {
      StatementPeriodFilter.all => true,
      StatementPeriodFilter.today => !localDate.isBefore(startOfToday),
      StatementPeriodFilter.thisWeek => !localDate.isBefore(startOfWeek),
      StatementPeriodFilter.thisMonth => !localDate.isBefore(startOfMonth),
    };
  }).toList();

  return newestFirst ? filtered.reversed.toList() : filtered;
}

// ============================================================================
// شاشة كشف الحساب التفصيلي للزبون أو المورد
// ============================================================================

class PersonStatementScreen extends StatefulWidget {
  const PersonStatementScreen({
    super.key,
    required this.db,
    required this.syncService,
    required this.accountId,
    this.initialName,
    this.initialAccountType,
  });

  final AppDatabase db;
  final SyncService syncService;
  final String accountId;
  final String? initialName;
  final String? initialAccountType;

  @override
  State<PersonStatementScreen> createState() => _PersonStatementScreenState();
}

class _PersonStatementScreenState extends State<PersonStatementScreen> {
  StatementTypeFilter _typeFilter = StatementTypeFilter.all;
  StatementPeriodFilter _periodFilter = StatementPeriodFilter.all;
  bool _newestFirst = true;

  String _periodLabel(StatementPeriodFilter p) {
    return switch (p) {
      StatementPeriodFilter.all => 'الكل',
      StatementPeriodFilter.today => 'اليوم',
      StatementPeriodFilter.thisWeek => 'هذا الأسبوع',
      StatementPeriodFilter.thisMonth => 'هذا الشهر',
    };
  }

  String _typeLabel(StatementTypeFilter t) {
    return switch (t) {
      StatementTypeFilter.all => 'الكل',
      StatementTypeFilter.charges => 'ديون/فواتير',
      StatementTypeFilter.payments => 'دفعات/تحصيلات',
    };
  }

  String? _activeFilterSummary() {
    if (_typeFilter == StatementTypeFilter.all &&
        _periodFilter == StatementPeriodFilter.all) {
      return null;
    }
    return '${_typeLabel(_typeFilter)} • ${_periodLabel(_periodFilter)}';
  }

  Future<void> _callPhone(String phone) async {
    final cleaned = phone.replaceAll(RegExp(r'[^\d+]'), '');
    if (cleaned.isEmpty) return;
    final uri = Uri(scheme: 'tel', path: cleaned);
    final ok = await launchUrl(uri);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('تعذر فتح تطبيق الاتصال. الرقم: $phone'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _openWhatsApp(String phone, {String? message}) async {
    final waNumber = _normalizeWhatsAppNumber(phone);
    if (waNumber.isEmpty) return;
    final uri = Uri.https(
      'wa.me',
      '/$waNumber',
      message != null && message.isNotEmpty ? {'text': message} : null,
    );
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('تعذر فتح واتساب على هذا الجهاز.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  String _normalizeWhatsAppNumber(String phone) {
    var digits = phone.replaceAll(RegExp(r'\D'), '');
    if (digits.startsWith('00')) {
      digits = digits.substring(2);
    } else if (digits.startsWith('05') && digits.length == 10) {
      digits = '966${digits.substring(1)}';
    }
    return digits;
  }

  Future<void> _copyStatement(
    AccountStatementData data,
    List<StatementEntry> visibleEntries,
  ) async {
    final text = buildArabicStatementText(
      data,
      entriesToInclude: visibleEntries,
      filterDescription: _activeFilterSummary(),
    );
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('تم نسخ كشف الحساب إلى الحافظة بنجاح.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _shareStatement(
    AccountStatementData data,
    List<StatementEntry> visibleEntries,
  ) async {
    final text = buildArabicStatementText(
      data,
      entriesToInclude: visibleEntries,
      filterDescription: _activeFilterSummary(),
    );
    try {
      await SharePlus.instance.share(
        ShareParams(
          text: text,
          subject: 'كشف حساب ${data.account.name}',
        ),
      );
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('تم نسخ كشف الحساب إلى الحافظة لمشاركته.'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _handlePrimaryAction(AccountStatementData data) async {
    final isCustomer = data.account.accountType == AccountTypes.customer;
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => isCustomer
          ? RecordCustomerDebtDialog(
              db: widget.db,
              initialCustomerId: data.account.id,
            )
          : BuyGoodsDialog(
              db: widget.db,
              initialOnCredit: true,
              initialSupplierId: data.account.id,
            ),
    );
    if (saved == true) {
      widget.syncService.scheduleSync();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isCustomer
                  ? 'تم تسجيل الدين الجديد وتحديث الكشف.'
                  : 'تم تسجيل فاتورة الشراء وتحديث الكشف.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _handleSecondaryAction(AccountStatementData data) async {
    final isCustomer = data.account.accountType == AccountTypes.customer;
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => isCustomer
          ? ReceiveFromCustomerDialog(
              db: widget.db,
              initialCustomerId: data.account.id,
            )
          : PaySupplierDialog(
              db: widget.db,
              supplierBalance: AccountBalance(
                account: data.account,
                debitTotalBase: data.totalPayments,
                creditTotalBase: data.totalCharges,
                balanceInBase: data.currentBalance,
                balanceInAccountCurrency: data.currentBalance,
              ),
            ),
    );
    if (saved == true) {
      widget.syncService.scheduleSync();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isCustomer
                  ? 'تم تسجيل الدفعة المستلمة وتحديث الكشف.'
                  : 'تم تسجيل السداد للمورد وتحديث الكشف.',
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _confirmDeleteMovement(
    StatementEntry entry,
    bool isCustomer,
    String symbol,
  ) async {
    final label = statementMovementTypeLabel(
      entry: entry,
      isCustomer: isCustomer,
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('حذف الحركة'),
        content: Text(
          'هل تريد حذف "$label" بمبلغ ${formatMoney(entry.amountInAccountCurrency, symbol)}؟ سيُعاد احتساب الرصيد تلقائياً.',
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
      await widget.db.softDeleteTransaction(entry.movement.transaction.id);
      widget.syncService.scheduleSync();
    }
  }

  @override
  Widget build(BuildContext context) {
    final fallbackCustomer =
        widget.initialAccountType != AccountTypes.supplier;

    return StreamBuilder<AccountStatementData?>(
      stream: widget.db.watchAccountStatement(widget.accountId),
      builder: (context, snapshot) {
        final data = snapshot.data;

        if (snapshot.connectionState == ConnectionState.waiting &&
            data == null) {
          return Scaffold(
            appBar: AppBar(
              title: Text(
                widget.initialName ??
                    (fallbackCustomer ? 'كشف حساب زبون' : 'كشف حساب مورد'),
              ),
            ),
            body: const Center(child: CircularProgressIndicator()),
          );
        }

        if (data == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('كشف الحساب')),
            body: const Center(
              child: Text('لم يتم العثور على بيانات هذا الحساب.'),
            ),
          );
        }

        final acc = data.account;
        final isCustomer = acc.accountType == AccountTypes.customer;
        final visibleEntries = filterStatementEntries(
          data.entriesChronological,
          typeFilter: _typeFilter,
          periodFilter: _periodFilter,
          newestFirst: _newestFirst,
        );

        return Scaffold(
          appBar: AppBar(
            title: Text(
              isCustomer ? 'كشف حساب زبون' : 'كشف حساب مورد',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            actions: [
              IconButton(
                tooltip: 'نسخ الملخص',
                onPressed: () => _copyStatement(data, visibleEntries),
                icon: const Icon(Icons.copy_rounded),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 10),
                child: FilledButton.tonalIcon(
                  onPressed: () => _shareStatement(data, visibleEntries),
                  icon: const Icon(Icons.share_rounded, size: 18),
                  label: const Text('مشاركة الكشف'),
                ),
              ),
            ],
          ),
          body: RefreshIndicator(
            onRefresh: () => widget.syncService.syncNow(),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth >= 860;
                return Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1120),
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 96),
                      children: [
                        _StatementSummaryCard(
                          data: data,
                          isCustomer: isCustomer,
                          onCall: acc.phone != null &&
                                  acc.phone!.trim().isNotEmpty
                              ? () => _callPhone(acc.phone!)
                              : null,
                          onWhatsApp: acc.phone != null &&
                                  acc.phone!.trim().isNotEmpty
                              ? () => _openWhatsApp(
                                    acc.phone!,
                                    message: buildArabicStatementText(
                                      data,
                                      entriesToInclude: visibleEntries,
                                      filterDescription: _activeFilterSummary(),
                                    ),
                                  )
                              : null,
                          onPrimaryAction: () => _handlePrimaryAction(data),
                          onSecondaryAction: () => _handleSecondaryAction(data),
                          onCopy: () => _copyStatement(data, visibleEntries),
                          onShare: () => _shareStatement(data, visibleEntries),
                        ),
                        const SizedBox(height: 16),

                        // الفلاتر السريعة (نوع الحركة + الفترة الزمنية + الترتيب)
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      'الحركات التفصيلية (${visibleEntries.length})',
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.bold,
                                          ),
                                    ),
                                    TextButton.icon(
                                      onPressed: () => setState(
                                        () => _newestFirst = !_newestFirst,
                                      ),
                                      icon: Icon(
                                        _newestFirst
                                            ? Icons.arrow_downward_rounded
                                            : Icons.arrow_upward_rounded,
                                        size: 16,
                                      ),
                                      label: Text(
                                        _newestFirst
                                            ? 'الأحدث أولاً'
                                            : 'الأقدم أولاً',
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: StatementTypeFilter.values.map((t) {
                                    return FilterChip(
                                      selected: _typeFilter == t,
                                      label: Text(_typeLabel(t)),
                                      onSelected: (_) =>
                                          setState(() => _typeFilter = t),
                                    );
                                  }).toList(),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children:
                                      StatementPeriodFilter.values.map((p) {
                                    return ChoiceChip(
                                      selected: _periodFilter == p,
                                      label: Text(_periodLabel(p)),
                                      onSelected: (_) =>
                                          setState(() => _periodFilter = p),
                                    );
                                  }).toList(),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),

                        // جدول (لابتوب) أو بطاقات (هاتف) للحركات مع الرصيد التراكمي
                        if (visibleEntries.isEmpty)
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 36,
                              ),
                              child: Column(
                                children: [
                                  Icon(
                                    Icons.receipt_long_outlined,
                                    size: 48,
                                    color: Colors.grey.shade400,
                                  ),
                                  const SizedBox(height: 10),
                                  Text(
                                    data.entriesChronological.isEmpty
                                        ? 'لا توجد حركات مسجلة بعد.'
                                        : 'لا توجد حركات تطابق التصفية الحالية.',
                                    style:
                                        TextStyle(color: Colors.grey.shade700),
                                  ),
                                ],
                              ),
                            ),
                          )
                        else if (isWide)
                          _DesktopStatementTable(
                            entries: visibleEntries,
                            isCustomer: isCustomer,
                            currencySymbol: data.currencySymbol,
                            onDelete: (entry) => _confirmDeleteMovement(
                              entry,
                              isCustomer,
                              data.currencySymbol,
                            ),
                          )
                        else
                          ListView.separated(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            itemCount: visibleEntries.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 8),
                            itemBuilder: (context, index) {
                              final entry = visibleEntries[index];
                              return _MobileStatementCard(
                                entry: entry,
                                isCustomer: isCustomer,
                                currencySymbol: data.currencySymbol,
                                onDelete: () => _confirmDeleteMovement(
                                  entry,
                                  isCustomer,
                                  data.currencySymbol,
                                ),
                              );
                            },
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          bottomNavigationBar: SafeArea(
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              decoration: BoxDecoration(
                color: Colors.white,
                border: Border(top: BorderSide(color: Colors.grey.shade200)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => _handlePrimaryAction(data),
                      style: FilledButton.styleFrom(
                        backgroundColor: isCustomer
                            ? const Color(0xFFD97706)
                            : const Color(0xFF1D4ED8),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      icon: Icon(
                        isCustomer
                            ? Icons.post_add_rounded
                            : Icons.shopping_bag_outlined,
                      ),
                      label: Text(
                        isCustomer ? 'سجّل دين جديد' : 'سجّل فاتورة شراء',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => _handleSecondaryAction(data),
                      style: FilledButton.styleFrom(
                        backgroundColor: isCustomer
                            ? const Color(0xFF15803D)
                            : const Color(0xFFDC2626),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      icon: Icon(
                        isCustomer
                            ? Icons.payments_rounded
                            : Icons.send_rounded,
                      ),
                      label: Text(
                        isCustomer ? 'استلمت دفعة' : 'سددت دفعة',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

// ============================================================================
// بطاقة الملخص العلوية في كشف الحساب
// ============================================================================

class _StatementSummaryCard extends StatelessWidget {
  const _StatementSummaryCard({
    required this.data,
    required this.isCustomer,
    required this.onPrimaryAction,
    required this.onSecondaryAction,
    required this.onCopy,
    required this.onShare,
    this.onCall,
    this.onWhatsApp,
  });

  final AccountStatementData data;
  final bool isCustomer;
  final VoidCallback onPrimaryAction;
  final VoidCallback onSecondaryAction;
  final VoidCallback onCopy;
  final VoidCallback onShare;
  final VoidCallback? onCall;
  final VoidCallback? onWhatsApp;

  @override
  Widget build(BuildContext context) {
    final acc = data.account;
    final symbol = data.currencySymbol;
    final balance = data.currentBalance;
    final statusLabel = statementBalanceStatusLabel(
      isCustomer: isCustomer,
      balance: balance,
    );

    final Color balanceColor;
    if (balance.abs() < 0.005) {
      balanceColor = Colors.teal.shade700;
    } else if (isCustomer) {
      balanceColor =
          balance > 0 ? const Color(0xFFD97706) : const Color(0xFF0F766E);
    } else {
      balanceColor =
          balance > 0 ? const Color(0xFFDC2626) : const Color(0xFF0F766E);
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 26,
                  backgroundColor: balanceColor.withValues(alpha: 0.12),
                  child: Icon(
                    isCustomer
                        ? Icons.person_rounded
                        : Icons.local_shipping_rounded,
                    color: balanceColor,
                    size: 28,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        acc.name,
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                      ),
                      const SizedBox(height: 4),
                      if (acc.phone != null && acc.phone!.trim().isNotEmpty)
                        Row(
                          children: [
                            Icon(
                              Icons.phone_outlined,
                              size: 15,
                              color: Colors.grey.shade600,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              acc.phone!.trim(),
                              style: TextStyle(
                                color: Colors.grey.shade700,
                                fontSize: 14,
                              ),
                            ),
                          ],
                        )
                      else
                        Text(
                          'لا يوجد رقم جوال مسجل',
                          style: TextStyle(
                            color: Colors.grey.shade500,
                            fontSize: 13,
                          ),
                        ),
                    ],
                  ),
                ),
                if (onCall != null || onWhatsApp != null)
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (onCall != null)
                        IconButton.filledTonal(
                          tooltip: 'اتصال',
                          onPressed: onCall,
                          icon: const Icon(Icons.call_rounded, size: 20),
                        ),
                      if (onWhatsApp != null)
                        IconButton.filledTonal(
                          tooltip: 'إرسال الكشف عبر واتساب',
                          style: IconButton.styleFrom(
                            backgroundColor: const Color(0xFFE7F8EE),
                            foregroundColor: const Color(0xFF128C7E),
                          ),
                          onPressed: onWhatsApp,
                          icon: const Icon(Icons.chat_rounded, size: 20),
                        ),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: 16),

            // بطاقة الرصيد المستحق بوضوح
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                color: balanceColor.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: balanceColor.withValues(alpha: 0.28),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          statusLabel,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: balanceColor,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'الرصيد الحالي المستحق',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    formatMoney(balance.abs(), symbol),
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: balanceColor,
                        ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // ملخص سريع: إجمالي الديون/الفواتير وإجمالي المدفوعات/التحصيلات
            Row(
              children: [
                Expanded(
                  child: _MiniTotalTile(
                    label: isCustomer ? 'إجمالي الديون' : 'إجمالي الفواتير',
                    value: formatMoney(data.totalCharges, symbol),
                    color: Colors.orange.shade800,
                    icon: Icons.arrow_upward_rounded,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _MiniTotalTile(
                    label: isCustomer ? 'إجمالي التحصيلات' : 'إجمالي المدفوعات',
                    value: formatMoney(data.totalPayments, symbol),
                    color: Colors.green.shade700,
                    icon: Icons.arrow_downward_rounded,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            // أزرار سريعة للنسخ والمشاركة
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: onCopy,
                  icon: const Icon(Icons.copy_rounded, size: 17),
                  label: const Text('نسخ الملخص'),
                ),
                OutlinedButton.icon(
                  onPressed: onShare,
                  icon: const Icon(Icons.share_rounded, size: 17),
                  label: const Text('مشاركة الكشف'),
                ),
                if (onWhatsApp != null)
                  OutlinedButton.icon(
                    onPressed: onWhatsApp,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF128C7E),
                    ),
                    icon: const Icon(Icons.chat_outlined, size: 17),
                    label: const Text('إرسال واتساب'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniTotalTile extends StatelessWidget {
  const _MiniTotalTile({
    required this.label,
    required this.value,
    required this.color,
    required this.icon,
  });

  final String label;
  final String value;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: color),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey.shade700,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerRight,
            child: Text(
              value,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 15.5,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// عرض الجدول المفصل على شاشة اللابتوب مع الرصيد التراكمي بعد كل حركة
// ============================================================================

class _DesktopStatementTable extends StatelessWidget {
  const _DesktopStatementTable({
    required this.entries,
    required this.isCustomer,
    required this.currencySymbol,
    required this.onDelete,
  });

  final List<StatementEntry> entries;
  final bool isCustomer;
  final String currencySymbol;
  final void Function(StatementEntry entry) onDelete;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Container(
            color: Colors.grey.shade100,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: const Row(
              children: [
                Expanded(
                  flex: 2,
                  child: Text(
                    'التاريخ والوقت',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(
                    'نوع الحركة',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                ),
                Expanded(
                  flex: 3,
                  child: Text(
                    'الملاحظة',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(
                    'المبلغ',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: Text(
                    'الرصيد بعد الحركة',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                ),
                SizedBox(width: 68),
              ],
            ),
          ),
          const Divider(height: 1),
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: entries.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              final entry = entries[index];
              final tx = entry.movement.transaction;
              final dateStr = intl.DateFormat('yyyy/MM/dd - HH:mm')
                  .format(tx.txDate.toLocal());
              final typeLabel = statementMovementTypeLabel(
                entry: entry,
                isCustomer: isCustomer,
              );
              final color = entry.isCharge
                  ? Colors.orange.shade800
                  : Colors.green.shade700;
              final sign = entry.isCharge ? '+' : '-';
              final noteText = _buildMovementNote(entry, isCustomer);
              final runningStatus = statementBalanceStatusLabel(
                isCustomer: isCustomer,
                balance: entry.runningBalanceAfter,
              );

              return Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: Text(
                        dateStr,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Row(
                        children: [
                          Icon(
                            entry.isCharge
                                ? Icons.arrow_upward_rounded
                                : Icons.arrow_downward_rounded,
                            size: 16,
                            color: color,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              typeLabel,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      flex: 3,
                      child: Text(
                        noteText.isEmpty ? '—' : noteText,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          color: Colors.grey.shade700,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Text(
                        '$sign${formatMoney(entry.amountInAccountCurrency, currencySymbol)}',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: color,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            formatMoney(
                              entry.runningBalanceAfter.abs(),
                              currencySymbol,
                            ),
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            runningStatus,
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.grey.shade600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(
                      width: 68,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Icon(
                            tx.isSynced
                                ? Icons.cloud_done_outlined
                                : Icons.cloud_upload_outlined,
                            size: 16,
                            color: tx.isSynced
                                ? Colors.teal
                                : Colors.amber.shade800,
                          ),
                          IconButton(
                            tooltip: 'حذف الحركة',
                            icon: Icon(
                              Icons.delete_outline,
                              size: 18,
                              color: Colors.red.shade400,
                            ),
                            onPressed: () => onDelete(entry),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

// ============================================================================
// عرض البطاقات المفصلة على شاشة الهاتف مع الرصيد التراكمي بعد كل حركة
// ============================================================================

class _MobileStatementCard extends StatelessWidget {
  const _MobileStatementCard({
    required this.entry,
    required this.isCustomer,
    required this.currencySymbol,
    required this.onDelete,
  });

  final StatementEntry entry;
  final bool isCustomer;
  final String currencySymbol;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final tx = entry.movement.transaction;
    final dateStr =
        intl.DateFormat('yyyy/MM/dd - HH:mm').format(tx.txDate.toLocal());
    final typeLabel = statementMovementTypeLabel(
      entry: entry,
      isCustomer: isCustomer,
    );
    final color =
        entry.isCharge ? Colors.orange.shade800 : Colors.green.shade700;
    final sign = entry.isCharge ? '+' : '-';
    final noteText = _buildMovementNote(entry, isCustomer);
    final runningStatus = statementBalanceStatusLabel(
      isCustomer: isCustomer,
      balance: entry.runningBalanceAfter,
    );

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 19,
                  backgroundColor: color.withValues(alpha: 0.12),
                  child: Icon(
                    entry.isCharge
                        ? Icons.arrow_upward_rounded
                        : Icons.arrow_downward_rounded,
                    color: color,
                    size: 18,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        typeLabel,
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                        ),
                      ),
                      Text(
                        dateStr,
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ],
                  ),
                ),
                Text(
                  '$sign${formatMoney(entry.amountInAccountCurrency, currencySymbol)}',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 16,
                    color: color,
                  ),
                ),
              ],
            ),
            if (noteText.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                noteText,
                style: TextStyle(fontSize: 13, color: Colors.grey.shade800),
              ),
            ],
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: Colors.grey.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.grey.shade200),
              ),
              child: Row(
                children: [
                  Text(
                    'الرصيد بعد الحركة:',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey.shade700,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${formatMoney(entry.runningBalanceAfter.abs(), currencySymbol)} ($runningStatus)',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                  Icon(
                    tx.isSynced
                        ? Icons.cloud_done_outlined
                        : Icons.cloud_upload_outlined,
                    size: 15,
                    color: tx.isSynced ? Colors.teal : Colors.amber.shade800,
                  ),
                  const SizedBox(width: 6),
                  InkWell(
                    onTap: onDelete,
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Icons.delete_outline,
                        size: 18,
                        color: Colors.red.shade400,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _buildMovementNote(StatementEntry entry, bool isCustomer) {
  final tx = entry.movement.transaction;
  final rawNote = (tx.description ?? '').trim();

  if (tx.txType == TransactionTypes.customerPay) {
    final where = 'إلى ${entry.movement.debitAccountName}';
    return rawNote.isEmpty ? where : '$where • $rawNote';
  }
  if (tx.txType == TransactionTypes.supplierPay) {
    final where = 'من ${entry.movement.creditAccountName}';
    return rawNote.isEmpty ? where : '$where • $rawNote';
  }
  return rawNote;
}
