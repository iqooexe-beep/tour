import 'dart:io';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';

const appName = 'Touropia';
const accent = Color(0xFF4DE1FF);
const bg = Color(0xFF07111F);
const panel = Color(0xFF102137);
const money = '৳';
final _id = const Uuid();
final _number = NumberFormat('#,##0.00');
String cash(num n) => '$money${_number.format(n)}';
String dateLabel(String? value) => value == null ? '—' : DateFormat('dd MMM yyyy').format(DateTime.tryParse(value) ?? DateTime.now());
String nowIso() => DateTime.now().toIso8601String();

class Store {
  static Database? _db;
  static Future<Database> get db async {
    if (_db != null) return _db!;
    final path = p.join(await getDatabasesPath(), 'touropia.db');
    _db = await openDatabase(path, version: 1, onConfigure: (d) async => d.execute('PRAGMA foreign_keys = ON'), onOpen: (d) async { await d.execute('CREATE TABLE IF NOT EXISTS app_settings(key TEXT PRIMARY KEY, value TEXT NOT NULL)'); }, onCreate: (d, v) async {
      await d.execute('CREATE TABLE tours(id TEXT PRIMARY KEY, name TEXT NOT NULL, destination TEXT NOT NULL DEFAULT "", start_date TEXT, end_date TEXT, created_at TEXT NOT NULL)');
      await d.execute('CREATE TABLE members(id TEXT PRIMARY KEY, tour_id TEXT NOT NULL REFERENCES tours(id) ON DELETE CASCADE, name TEXT NOT NULL, phone TEXT, created_at TEXT NOT NULL)');
      await d.execute('CREATE TABLE deposits(id TEXT PRIMARY KEY, tour_id TEXT NOT NULL REFERENCES tours(id) ON DELETE CASCADE, member_id TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE, amount REAL NOT NULL CHECK(amount > 0), date TEXT NOT NULL, note TEXT)');
      await d.execute('CREATE TABLE expenses(id TEXT PRIMARY KEY, tour_id TEXT NOT NULL REFERENCES tours(id) ON DELETE CASCADE, title TEXT NOT NULL, category TEXT NOT NULL, amount REAL NOT NULL CHECK(amount > 0), date TEXT NOT NULL, type TEXT NOT NULL CHECK(type IN ("shared","individual")), note TEXT, member_id TEXT REFERENCES members(id) ON DELETE CASCADE)');
      await d.execute('CREATE TABLE expense_shares(id TEXT PRIMARY KEY, expense_id TEXT NOT NULL REFERENCES expenses(id) ON DELETE CASCADE, member_id TEXT NOT NULL REFERENCES members(id) ON DELETE CASCADE, amount REAL NOT NULL CHECK(amount >= 0))');
      await d.execute('CREATE TABLE bookings(id TEXT PRIMARY KEY, tour_id TEXT NOT NULL REFERENCES tours(id) ON DELETE CASCADE, title TEXT NOT NULL, kind TEXT NOT NULL, amount REAL NOT NULL DEFAULT 0, date TEXT NOT NULL, status TEXT NOT NULL, note TEXT, expense_id TEXT REFERENCES expenses(id) ON DELETE SET NULL)');
      await d.execute('CREATE INDEX idx_members_tour ON members(tour_id)');
      await d.execute('CREATE INDEX idx_deposits_tour ON deposits(tour_id)');
      await d.execute('CREATE INDEX idx_expenses_tour ON expenses(tour_id)');
    });
    return _db!;
  }
  static Future<List<Map<String, dynamic>>> query(String sql, [List<Object?> args = const []]) async => (await db).rawQuery(sql, args);
  static Future<String> getTheme() async { final rows = await query('SELECT value FROM app_settings WHERE key=?', ['theme']); return rows.isEmpty ? 'dark' : rows.first['value'] as String; }
  static Future<void> saveTheme(String value) async { await (await db).insert('app_settings', {'key': 'theme', 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace); }
  static Future<void> createTour(String name, String destination, String? start, String? end) async {
    final d = await db; final id = _id.v4();
    await d.insert('tours', {'id': id, 'name': name, 'destination': destination, 'start_date': start, 'end_date': end, 'created_at': nowIso()});
    AppState.instance.activeTourId = id; await AppState.instance.reload();
  }
  static Future<void> addMember(String name, String phone) async {
    // Insert only member identity fields; no budget is part of the app model.
    await (await db).insert('members', {'id': _id.v4(), 'tour_id': AppState.instance.activeTourId, 'name': name, 'phone': phone, 'created_at': nowIso()});
    await AppState.instance.reload();
  }
  static Future<void> addDeposit(String memberId, double amount, DateTime date, String note) async {
    await (await db).insert('deposits', {'id': _id.v4(), 'tour_id': AppState.instance.activeTourId, 'member_id': memberId, 'amount': amount, 'date': date.toIso8601String(), 'note': note});
    await AppState.instance.reload();
  }
  static Future<void> addExpense({required String title, required String category, required double amount, required DateTime date, required String type, required String note, required List<String> memberIds}) async {
    final d = await db; final tourId = AppState.instance.activeTourId!; final expenseId = _id.v4();
    await d.transaction((txn) async {
      await txn.insert('expenses', {'id': expenseId, 'tour_id': tourId, 'title': title, 'category': category, 'amount': amount, 'date': date.toIso8601String(), 'type': type, 'note': note, 'member_id': type == 'individual' ? memberIds.first : null});
      final cents = (amount * 100).round(); final base = cents ~/ memberIds.length; final remainder = cents % memberIds.length;
      for (var i = 0; i < memberIds.length; i++) {
        final shareCents = base + (i < remainder ? 1 : 0);
        await txn.insert('expense_shares', {'id': _id.v4(), 'expense_id': expenseId, 'member_id': memberIds[i], 'amount': shareCents / 100});
      }
    });
    await AppState.instance.reload();
  }
  static Future<void> addBooking(String title, String kind, double amount, DateTime date, String status, String note, List<String> memberIds) async {
    final d = await db; final bookingId = _id.v4();
    await d.transaction((txn) async {
      String? expenseId;
      if (status == 'Paid' && amount > 0 && memberIds.isNotEmpty) {
        expenseId = _id.v4();
        await txn.insert('expenses', {'id': expenseId, 'tour_id': AppState.instance.activeTourId, 'title': 'Booking: $title', 'category': 'Booking - $kind', 'amount': amount, 'date': date.toIso8601String(), 'type': 'shared', 'note': note, 'member_id': null});
        final cents = (amount * 100).round(), base = cents ~/ memberIds.length, remainder = cents % memberIds.length;
        for (var i = 0; i < memberIds.length; i++) { await txn.insert('expense_shares', {'id': _id.v4(), 'expense_id': expenseId, 'member_id': memberIds[i], 'amount': (base + (i < remainder ? 1 : 0)) / 100}); }
      }
      await txn.insert('bookings', {'id': bookingId, 'tour_id': AppState.instance.activeTourId, 'title': title, 'kind': kind, 'amount': amount, 'date': date.toIso8601String(), 'status': status, 'note': note, 'expense_id': expenseId});
    });
    await AppState.instance.reload();
  }
  static Future<void> deleteRecord(String table, String id) async {
    if (!['deposits', 'expenses', 'bookings'].contains(table)) return;
    await (await db).delete(table, where: 'id=?', whereArgs: [id]); await AppState.instance.reload();
  }
}

class AppState extends ChangeNotifier {
  AppState._(); static final instance = AppState._();
  List<Map<String, dynamic>> tours = []; String? activeTourId; String themeMode = 'dark';
  Future<void> loadTheme() async { themeMode = await Store.getTheme(); notifyListeners(); }
  Future<void> setTheme(String value) async { if (!['light', 'dark', 'black'].contains(value)) return; themeMode = value; await Store.saveTheme(value); notifyListeners(); }
  Map<String, dynamic>? get tour { for (final t in tours) { if (t['id'] == activeTourId) return t; } return null; }
  Future<void> reload() async { tours = await Store.query('SELECT * FROM tours ORDER BY created_at DESC'); if (!tours.any((t) => t['id'] == activeTourId)) activeTourId = tours.isEmpty ? null : tours.first['id'] as String; notifyListeners(); }
}

Future<List<Map<String, dynamic>>> getMembers() => Store.query('SELECT * FROM members WHERE tour_id=? ORDER BY name', [AppState.instance.activeTourId]);
Future<List<Map<String, dynamic>>> getDeposits() => Store.query('SELECT d.*,m.name member_name FROM deposits d JOIN members m ON m.id=d.member_id WHERE d.tour_id=? ORDER BY d.date DESC', [AppState.instance.activeTourId]);
Future<List<Map<String, dynamic>>> getExpenses() => Store.query('SELECT e.*, m.name AS member_name FROM expenses AS e LEFT JOIN members AS m ON m.id = e.member_id WHERE e.tour_id=? ORDER BY e.date DESC', [AppState.instance.activeTourId]);
Future<List<Map<String, dynamic>>> getBookings() => Store.query('SELECT * FROM bookings WHERE tour_id=? ORDER BY date DESC', [AppState.instance.activeTourId]);
Future<Map<String, double>> getTotals() async {
  final id = AppState.instance.activeTourId; if (id == null) return {'deposits': 0, 'expenses': 0, 'balance': 0};
  final r = await Store.query('SELECT (SELECT COALESCE(SUM(amount),0) FROM deposits WHERE tour_id=?) deposits, (SELECT COALESCE(SUM(amount),0) FROM expenses WHERE tour_id=?) expenses', [id, id]);
  final row = r.first; final deposits = (row['deposits'] as num).toDouble(), expenses = (row['expenses'] as num).toDouble();
  return {'deposits': deposits, 'expenses': expenses, 'balance': deposits - expenses};
}
Future<List<Map<String, dynamic>>> getMemberLedger() => Store.query('''
  SELECT
    m.id,
    m.name,
    m.phone,
    COALESCE(d.deposited, 0) AS deposited,
    COALESCE(s.shared, 0) AS shared,
    COALESCE(i.personal, 0) AS personal
  FROM members AS m
  LEFT JOIN (
    SELECT member_id, SUM(amount) AS deposited
    FROM deposits
    GROUP BY member_id
  ) AS d ON d.member_id = m.id
  LEFT JOIN (
    SELECT es.member_id, SUM(es.amount) AS shared
    FROM expense_shares AS es
    INNER JOIN expenses AS e ON e.id = es.expense_id
    WHERE e.type = 'shared'
    GROUP BY es.member_id
  ) AS s ON s.member_id = m.id
  LEFT JOIN (
    SELECT es.member_id, SUM(es.amount) AS personal
    FROM expense_shares AS es
    INNER JOIN expenses AS e ON e.id = es.expense_id
    WHERE e.type = 'individual'
    GROUP BY es.member_id
  ) AS i ON i.member_id = m.id
  WHERE m.tour_id = ?
  ORDER BY m.name
''', [AppState.instance.activeTourId]);

void main() async { WidgetsFlutterBinding.ensureInitialized(); await AppState.instance.reload(); await AppState.instance.loadTheme(); runApp(const TouropiaApp()); }
ThemeData buildTouropiaTheme(String mode) {
  final isLight = mode == 'light';
  final isBlack = mode == 'black';
  final brightness = isLight ? Brightness.light : Brightness.dark;
  final background = isLight ? const Color(0xFFF3F6FA) : (isBlack ? const Color(0xFF000000) : bg);
  final surface = isLight ? const Color(0xFFFFFFFF) : (isBlack ? const Color(0xFF101010) : panel);
  final input = isLight ? const Color(0xFFE9EEF5) : (isBlack ? const Color(0xFF191919) : const Color(0xFF172B42));
  final scheme = ColorScheme.fromSeed(seedColor: accent, brightness: brightness, surface: surface);
  return ThemeData(useMaterial3: true, brightness: brightness, scaffoldBackgroundColor: background, colorScheme: scheme, appBarTheme: AppBarTheme(backgroundColor: background, foregroundColor: scheme.onSurface, elevation: 0), drawerTheme: DrawerThemeData(backgroundColor: surface), navigationBarTheme: NavigationBarThemeData(backgroundColor: surface, indicatorColor: accent.withValues(alpha: isLight ? .18 : .20)), cardTheme: CardThemeData(color: surface, elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18))), inputDecorationTheme: InputDecorationTheme(filled: true, fillColor: input, contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 17), border: OutlineInputBorder(borderRadius: BorderRadius.circular(13), borderSide: BorderSide.none)));
}
class TouropiaApp extends StatelessWidget {
  const TouropiaApp({super.key});
  @override Widget build(BuildContext context) => AnimatedBuilder(animation: AppState.instance, builder: (context, _) => MaterialApp(title: appName, debugShowCheckedModeBanner: false, theme: buildTouropiaTheme(AppState.instance.themeMode), home: const AppShell()));
}

class AppShell extends StatefulWidget { const AppShell({super.key}); @override State<AppShell> createState() => _AppShellState(); }
class _AppShellState extends State<AppShell> {
  String section = 'Home';
  final List<String> _sectionHistory = [];

  void _openSection(String nextSection) {
    if (nextSection == section) return;
    setState(() {
      _sectionHistory.add(section);
      section = nextSection;
    });
  }

  void _goBackWithinApp() {
    if (_sectionHistory.isEmpty) return;
    setState(() {
      section = _sectionHistory.removeLast();
    });
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: AppState.instance,
        builder: (context, _) {
          final pages = <String, Widget>{
            'Home': const HomePage(),
            'Deposit': const DepositPage(),
            'Members': const MembersPage(),
            'Expenses & Bookings': const ExpensePage(individual: false),
            'Individual Expenses': const ExpensePage(individual: true),
            'Reports': const ReportsPage(),
            'Settings': const SettingsPage(),
          };

          return PopScope(
            canPop: _sectionHistory.isEmpty,
            onPopInvokedWithResult: (didPop, result) {
              if (!didPop && _sectionHistory.isNotEmpty) {
                _goBackWithinApp();
              }
            },
            child: Scaffold(
              appBar: AppBar(
                title: Text(section, style: const TextStyle(fontWeight: FontWeight.w800)),
                actions: [
                  if (AppState.instance.tours.isNotEmpty)
                    PopupMenuButton<String>(
                      icon: const Icon(Icons.swap_horiz),
                      onSelected: (id) async {
                        AppState.instance.activeTourId = id;
                        await AppState.instance.reload();
                        if (!mounted) return;
                        setState(() {
                          _sectionHistory.clear();
                          section = 'Home';
                        });
                      },
                      itemBuilder: (_) => AppState.instance.tours
                          .map((t) => PopupMenuItem(value: t['id'] as String, child: Text(t['name'] as String)))
                          .toList(),
                    ),
                  IconButton(
                    tooltip: 'New tour',
                    onPressed: () => showTourDialog(context),
                    icon: const Icon(Icons.add_circle_outline),
                  ),
                ],
              ),
              drawer: Drawer(
                child: SafeArea(
                  child: Column(
                    children: [
                      const Padding(
                        padding: EdgeInsets.all(22),
                        child: Row(children: [
                          Icon(Icons.travel_explore, color: accent, size: 34),
                          SizedBox(width: 12),
                          Text('TOUROPIA', style: TextStyle(fontWeight: FontWeight.w900, fontSize: 21, letterSpacing: 2)),
                        ]),
                      ),
                      if (AppState.instance.tour != null)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          child: Text(AppState.instance.tour!['name'] as String, style: const TextStyle(color: accent)),
                        ),
                      const Divider(),
                      Expanded(
                        child: ListView(children: [
                          _drawerItem(Icons.home, 'Home'),
                          _drawerItem(Icons.account_balance_wallet, 'Deposit'),
                          _drawerItem(Icons.people, 'Members'),
                          _drawerItem(Icons.receipt_long, 'Expenses & Bookings'),
                          _drawerItem(Icons.person_pin, 'Individual Expenses'),
                          _drawerItem(Icons.analytics, 'Reports'),
                          _drawerItem(Icons.settings, 'Settings'),
                        ]),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text('100% offline • Stored on this device', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .45))),
                      ),
                    ],
                  ),
                ),
              ),
              body: pages[section]!,
              bottomNavigationBar: NavigationBar(
                selectedIndex: section == 'Deposit' ? 1 : 0,
                onDestinationSelected: (i) => _openSection(i == 0 ? 'Home' : 'Deposit'),
                destinations: const [
                  NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Home'),
                  NavigationDestination(icon: Icon(Icons.wallet_outlined), selectedIcon: Icon(Icons.wallet), label: 'Deposit'),
                ],
              ),
            ),
          );
        },
      );

  Widget _drawerItem(IconData icon, String label) => ListTile(
        leading: Icon(icon, color: section == label ? accent : Theme.of(context).colorScheme.onSurface.withValues(alpha: .72)),
        title: Text(label),
        selected: section == label,
        onTap: () {
          Navigator.pop(context);
          _openSection(label);
        },
      );
}

class EmptyTour extends StatelessWidget { const EmptyTour({super.key}); @override Widget build(BuildContext context) => Center(child: Padding(padding: const EdgeInsets.all(28), child: Column(mainAxisSize: MainAxisSize.min, children: [const Icon(Icons.explore_outlined, size: 72, color: accent), const SizedBox(height: 18), const Text('Your next journey starts here', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)), const SizedBox(height: 8), Text('Create a tour, add your members and start tracking every taka — all offline.', textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .60))), const SizedBox(height: 22), FilledButton.icon(onPressed: () => showTourDialog(context), icon: const Icon(Icons.add), label: const Text('Create your first tour'))]))); }

class HomePage extends StatelessWidget {
  const HomePage({super.key});
  @override
  Widget build(BuildContext context) {
    if (AppState.instance.tour == null) return const EmptyTour();
    return FutureBuilder<List<dynamic>>(
      future: Future.wait([getTotals(), getMemberLedger(), getExpenses(), getBookings()]),
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('Could not load dashboard: ${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final t = snap.data![0] as Map<String, double>;
        final members = snap.data![1] as List<Map<String, dynamic>>;
        final expenses = snap.data![2] as List<Map<String, dynamic>>;
        final bookings = snap.data![3] as List<Map<String, dynamic>>;
        return RefreshIndicator(
          onRefresh: AppState.instance.reload,
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Container(padding: const EdgeInsets.all(20), decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFF123D55), Color(0xFF102137)]), borderRadius: BorderRadius.circular(22)), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(AppState.instance.tour!['destination'] as String? ?? '', style: const TextStyle(color: accent)), const SizedBox(height: 5), Text(AppState.instance.tour!['name'] as String, style: const TextStyle(fontSize: 23, fontWeight: FontWeight.w800)), const SizedBox(height: 16), const Text('AVAILABLE TOUR CASH', style: TextStyle(color: Colors.white70, letterSpacing: 1.2, fontSize: 11)), Text(cash(t['balance']!), style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w900, color: accent))]),
            ),
            const SizedBox(height: 14),
            GridView.count(crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), crossAxisSpacing: 10, mainAxisSpacing: 10, childAspectRatio: 1.65, children: [_stat(context, 'Total collected', t['deposits']!, Icons.savings), _stat(context, 'Total expenses', t['expenses']!, Icons.receipt_long), _stat(context, 'Members', members.length.toDouble(), Icons.people, isCount: true)]),
            const SizedBox(height: 18),
            _sectionTitle('Member overview'),
            if (members.isEmpty) const _EmptyLine('Add members to see individual balances.') else ...members.take(5).map((m) {
              final deposited = (m['deposited'] as num).toDouble();
              final spent = (m['shared'] as num).toDouble() + (m['personal'] as num).toDouble();
              final balance = deposited - spent;
              return Card(child: ListTile(title: Text(m['name'] as String), trailing: Text(cash(balance), style: const TextStyle(color: accent, fontWeight: FontWeight.bold)), onTap: () => showMemberDetails(context, m)));
            }),
            const SizedBox(height: 14),
            _sectionTitle('Recent activity'),
            if (expenses.isEmpty && bookings.isEmpty) const _EmptyLine('Your recent transactions will appear here.') else ...expenses.take(4).map((e) => TxnTile(title: e['title'] as String, subtitle: '${e['category']} • ${dateLabel(e['date'] as String)}', amount: -(e['amount'] as num).toDouble())),
          ]),
        );
      },
    );
  }
}
Widget _stat(BuildContext context, String label, num value, IconData icon, {bool isCount = false}) => Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Icon(icon, color: accent), Text(isCount ? value.toInt().toString() : cash(value), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)), Text(label, style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .60), fontSize: 12))])));
Widget _sectionTitle(String title) => Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)));
class _EmptyLine extends StatelessWidget { final String text; const _EmptyLine(this.text); @override Widget build(BuildContext context) => Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text(text, style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .54)))); }

class TxnTile extends StatelessWidget { final String title, subtitle; final double amount; final VoidCallback? onDelete; const TxnTile({super.key, required this.title, required this.subtitle, required this.amount, this.onDelete}); @override Widget build(BuildContext context) => Card(child: ListTile(leading: CircleAvatar(backgroundColor: amount < 0 ? Colors.orange.withValues(alpha: .13) : accent.withValues(alpha: .13), child: Icon(amount < 0 ? Icons.south_west : Icons.north_east, color: amount < 0 ? Colors.orange : accent)), title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis), subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis), trailing: Row(mainAxisSize: MainAxisSize.min, children: [Text(cash(amount.abs()), style: TextStyle(fontWeight: FontWeight.bold, color: amount < 0 ? Colors.orange : accent)), if (onDelete != null) PopupMenuButton<String>(onSelected: (_) => onDelete!(), itemBuilder: (_) => const [PopupMenuItem(value: 'delete', child: Text('Delete'))])]))); }

class MembersPage extends StatefulWidget { const MembersPage({super.key}); @override State<MembersPage> createState() => _MembersPageState(); }
class _MembersPageState extends State<MembersPage> {
  @override
  Widget build(BuildContext context) => FutureBuilder<List<Map<String, dynamic>>>(
    future: getMemberLedger(),
    builder: (context, snapshot) {
      if (snapshot.hasError) return Center(child: Padding(padding: const EdgeInsets.all(20), child: Text('Could not load members: ${snapshot.error}', textAlign: TextAlign.center)));
      if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
      final members = snapshot.data!;
      return Scaffold(
        backgroundColor: Colors.transparent,
        floatingActionButton: FloatingActionButton.extended(onPressed: () async { await showMemberDialog(context); if (mounted) setState(() {}); }, icon: const Icon(Icons.person_add), label: const Text('Add member')),
        body: members.isEmpty ? const Center(child: Text('No members added yet.')) : ListView(
          padding: const EdgeInsets.all(12),
          children: members.map((member) => Card(child: ListTile(
            leading: const CircleAvatar(child: Icon(Icons.person_outline)),
            title: Text(member['name'] as String),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showMemberDetails(context, member),
          ))).toList(),
        ),
      );
    },
  );
}

Future<void> showMemberDetails(BuildContext context, Map<String, dynamic> member) async {
  final deposited = (member['deposited'] as num).toDouble();
  final shared = (member['shared'] as num).toDouble();
  final personal = (member['personal'] as num).toDouble();
  final spent = shared + personal;
  final remaining = deposited - spent;
  await showDialog<void>(context: context, builder: (dialogContext) => AlertDialog(
    title: Text(member['name'] as String),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      _memberDetailRow('Total deposited', deposited),
      _memberDetailRow('Shared expense share', shared),
      _memberDetailRow('Personal expenses', personal),
      const Divider(),
      _memberDetailRow('Remaining balance', remaining, emphasize: true),
      if ((member['phone'] as String?)?.trim().isNotEmpty == true) ListTile(contentPadding: EdgeInsets.zero, title: const Text('Phone'), trailing: Text(member['phone'] as String)),
    ])),
    actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close'))],
  ));
}

Widget _memberDetailRow(String label, double value, {bool emphasize = false}) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 7),
  child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Expanded(child: Text(label, style: TextStyle(fontWeight: emphasize ? FontWeight.bold : FontWeight.normal))), const SizedBox(width: 10), Text(cash(value), style: TextStyle(color: emphasize ? accent : null, fontWeight: emphasize ? FontWeight.bold : FontWeight.w600))]),
);

class DepositPage extends StatefulWidget { const DepositPage({super.key}); @override State<DepositPage> createState() => _DepositPageState(); }
class _DepositPageState extends State<DepositPage> { @override Widget build(BuildContext context) => FutureBuilder(future: Future.wait([getDeposits(), getTotals()]), builder: (context, snap) { if (!snap.hasData) return const Center(child: CircularProgressIndicator()); final list = snap.data![0] as List<Map<String,dynamic>>, totals = snap.data![1] as Map<String,double>; return Scaffold(backgroundColor: Colors.transparent, floatingActionButton: FloatingActionButton.extended(onPressed: () async { await showDepositDialog(context); setState(() {}); }, icon: const Icon(Icons.add), label: const Text('Add deposit')), body: ListView(padding: const EdgeInsets.all(14), children: [Card(child: ListTile(title: const Text('Total collected'), subtitle: Text('${list.length} deposit records'), trailing: Text(cash(totals['deposits']!), style: const TextStyle(color: accent, fontWeight: FontWeight.bold, fontSize: 18)))), const SizedBox(height: 10), if (list.isEmpty) const _EmptyLine('No deposits recorded yet.') else ...list.map((d) => TxnTile(title: d['member_name'] as String, subtitle: '${dateLabel(d['date'] as String)} • ${d['note'] ?? 'Deposit'}', amount: (d['amount'] as num).toDouble(), onDelete: () async { if (await confirm(context, 'Delete this deposit record?')) { await Store.deleteRecord('deposits', d['id'] as String); setState(() {}); } }))])); }); }

class ExpensePage extends StatefulWidget { final bool individual; const ExpensePage({super.key, required this.individual}); @override State<ExpensePage> createState() => _ExpensePageState(); }
class _ExpensePageState extends State<ExpensePage> {
  @override
  Widget build(BuildContext context) {
    if (widget.individual) {
      return FutureBuilder<List<Map<String, dynamic>>>(future: getExpenses(), builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('Could not load expenses: ${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final list = snap.data!.where((e) => e['type'] == 'individual').toList();
        return Scaffold(backgroundColor: Colors.transparent, floatingActionButton: FloatingActionButton.extended(onPressed: () async { await showExpenseDialog(context, true); if (mounted) setState(() {}); }, icon: const Icon(Icons.add), label: const Text('Add personal expense')), body: list.isEmpty ? const Center(child: Text('No individual expenses yet.')) : ListView(padding: const EdgeInsets.all(12), children: list.map((e) => TxnTile(title: e['title'] as String, subtitle: "Bought by: ${e['member_name'] ?? 'Unknown member'} • ${e['category']} • ${dateLabel(e['date'] as String)}${(e['note'] as String?)?.isNotEmpty == true ? ' • ${e['note']}' : ''}", amount: -(e['amount'] as num).toDouble(), onDelete: () async { if (await confirm(context, 'Delete this expense? The tour cash and member shares will be recalculated.')) { await Store.deleteRecord('expenses', e['id'] as String); if (mounted) setState(() {}); } })).toList()));
      });
    }
    return FutureBuilder<List<dynamic>>(future: Future.wait([getExpenses(), getBookings()]), builder: (context, snap) {
      if (snap.hasError) return Center(child: Padding(padding: const EdgeInsets.all(20), child: Text('Could not load expenses and bookings: ${snap.error}')));
      if (!snap.hasData) return const Center(child: CircularProgressIndicator());
      final expenses = (snap.data![0] as List<Map<String, dynamic>>).where((e) => e['type'] == 'shared' && !((e['category'] as String).startsWith('Booking -'))).toList();
      final bookings = snap.data![1] as List<Map<String, dynamic>>;
      return Scaffold(
        backgroundColor: Colors.transparent,
        floatingActionButton: null,
        body: ListView(padding: const EdgeInsets.all(12), children: [
          Row(children: [Expanded(child: FilledButton.icon(onPressed: () async { await showExpenseDialog(context, false); if (mounted) setState(() {}); }, icon: const Icon(Icons.add), label: const Text('Shared expense'))), const SizedBox(width: 8), Expanded(child: OutlinedButton.icon(onPressed: () async { await showBookingDialog(context); if (mounted) setState(() {}); }, icon: const Icon(Icons.event_available), label: const Text('Add booking')))]),
          const SizedBox(height: 16),
          _sectionTitle('Shared expenses'),
          if (expenses.isEmpty) const _EmptyLine('No shared expenses yet.') else ...expenses.map((e) => TxnTile(title: e['title'] as String, subtitle: '${e['category']} • ${dateLabel(e['date'] as String)}${(e['note'] as String?)?.isNotEmpty == true ? ' • ${e['note']}' : ''}', amount: -(e['amount'] as num).toDouble(), onDelete: () async { if (await confirm(context, 'Delete this expense? The tour cash and member shares will be recalculated.')) { await Store.deleteRecord('expenses', e['id'] as String); if (mounted) setState(() {}); } })),
          const SizedBox(height: 16),
          _sectionTitle('Bookings'),
          if (bookings.isEmpty) const _EmptyLine('No bookings added yet.') else ...bookings.map((b) => TxnTile(title: b['title'] as String, subtitle: '${b['kind']} • ${dateLabel(b['date'] as String)} • ${b['status']}', amount: -(b['amount'] as num).toDouble(), onDelete: () async { if (await confirm(context, 'Delete this booking and its linked expense, if paid?')) { await Store.deleteRecord('bookings', b['id'] as String); if (b['expense_id'] != null) await Store.deleteRecord('expenses', b['expense_id'] as String); if (mounted) setState(() {}); } })),
        ]),
      );
    });
  }
}

class ReportsPage extends StatelessWidget {
  const ReportsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<dynamic>>(
      future: Future.wait([getTotals(), getMemberLedger(), getExpenses(), getDeposits()]),
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Padding(padding: const EdgeInsets.all(20), child: Text('Could not load reports: ${snapshot.error}', textAlign: TextAlign.center)));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final totals = snapshot.data![0] as Map<String, double>;
        final members = snapshot.data![1] as List<Map<String, dynamic>>;
        final expenses = snapshot.data![2] as List<Map<String, dynamic>>;
        final deposits = snapshot.data![3] as List<Map<String, dynamic>>;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(child: Column(children: [
              _reportRow('Total collected', totals['deposits']!),
              _reportRow('Total expenses', totals['expenses']!),
              _reportRow('Available tour cash', totals['balance']!),
            ])),
            const SizedBox(height: 16),
            _sectionTitle('Member settlement overview'),
            ...members.map((member) {
              final deposited = (member['deposited'] as num).toDouble();
              final spent = (member['shared'] as num).toDouble() + (member['personal'] as num).toDouble();
              return Card(child: ListTile(
                title: Text(member['name'] as String),
                subtitle: Text('Deposited ${cash(deposited)} • Spent ${cash(spent)}'),
                trailing: Text(cash(deposited - spent), style: const TextStyle(color: accent, fontWeight: FontWeight.bold)),
              ));
            }),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () => makePdf(totals, members, expenses, deposits),
              icon: const Icon(Icons.picture_as_pdf),
              label: const Text('Export PDF report'),
            ),
          ],
        );
      },
    );
  }
}
Widget _reportRow(String label, double value) => Padding(padding: const EdgeInsets.all(14), child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text(label), Text(cash(value), style: const TextStyle(fontWeight: FontWeight.bold))]));
String _pdfAmount(num value) => _number.format(value);

Future<void> makePdf(Map<String, double> totals, List<Map<String, dynamic>> members, List<Map<String, dynamic>> expenses, List<Map<String, dynamic>> deposits) async {
  final doc = pw.Document();
  final tour = AppState.instance.tour;
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    build: (_) => [
      pw.Text('TOUROPIA - TOUR FINANCIAL REPORT', style: pw.TextStyle(fontSize: 19, fontWeight: pw.FontWeight.bold)),
      pw.SizedBox(height: 8),
      pw.Text('Tour: ${tour?['name'] ?? ''}'),
      pw.Text('Destination: ${tour?['destination'] ?? ''}'),
      pw.SizedBox(height: 14),
      pw.TableHelper.fromTextArray(data: [
        ['Summary', 'Amount'],
        ['Total deposits', _pdfAmount(totals['deposits']!)],
        ['Total expenses', _pdfAmount(totals['expenses']!)],
        ['Available cash', _pdfAmount(totals['balance']!)],
      ]),
      pw.SizedBox(height: 18),
      pw.Text('Member balances', style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
      pw.TableHelper.fromTextArray(data: [
        ['Member', 'Deposited', 'Shared expenses', 'Personal expenses', 'Balance'],
        ...members.map((m) => [m['name'], _pdfAmount((m['deposited'] as num).toDouble()), _pdfAmount((m['shared'] as num).toDouble()), _pdfAmount((m['personal'] as num).toDouble()), _pdfAmount((m['deposited'] as num).toDouble() - (m['shared'] as num).toDouble() - (m['personal'] as num).toDouble())]),
      ]),
      pw.SizedBox(height: 18),
      pw.Text('Expenses', style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
      pw.TableHelper.fromTextArray(data: [
        ['Description', 'Category', 'Date', 'Type', 'Amount'],
        ...expenses.map((e) => [e['title'], e['category'], dateLabel(e['date'] as String), e['type'], _pdfAmount((e['amount'] as num).toDouble())]),
      ]),
      pw.SizedBox(height: 18),
      pw.Text('Deposits', style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold)),
      pw.TableHelper.fromTextArray(data: [
        ['Member', 'Date', 'Note', 'Amount'],
        ...deposits.map((d) => [d['member_name'], dateLabel(d['date'] as String), d['note'] ?? '', _pdfAmount((d['amount'] as num).toDouble())]),
      ]),
    ],
  ));
  await Printing.layoutPdf(onLayout: (_) async => doc.save());
}

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Card(child: Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 8), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Appearance', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        const Text('Choose how Touropia looks on this device.'),
        const SizedBox(height: 8),
        RadioListTile<String>(contentPadding: EdgeInsets.zero, value: 'light', groupValue: AppState.instance.themeMode, onChanged: (v) { if (v != null) AppState.instance.setTheme(v); }, title: const Text('White theme'), secondary: const Icon(Icons.light_mode_outlined)),
        RadioListTile<String>(contentPadding: EdgeInsets.zero, value: 'dark', groupValue: AppState.instance.themeMode, onChanged: (v) { if (v != null) AppState.instance.setTheme(v); }, title: const Text('Current theme'), secondary: const Icon(Icons.dark_mode_outlined)),
        RadioListTile<String>(contentPadding: EdgeInsets.zero, value: 'black', groupValue: AppState.instance.themeMode, onChanged: (v) { if (v != null) AppState.instance.setTheme(v); }, title: const Text('Black theme'), secondary: const Icon(Icons.brightness_2_outlined)),
      ]))),
      Card(child: ListTile(leading: const Icon(Icons.backup), title: const Text('Backup tour data'), subtitle: const Text('Share a copy of your local database.'), onTap: () => backupDatabase(context))),
      Card(child: ListTile(leading: const Icon(Icons.restore), title: const Text('Restore tour data'), subtitle: const Text('Replace current data from a Touropia backup.'), onTap: () => restoreDatabase(context))),
      Card(child: ListTile(leading: const Icon(Icons.lock_outline), title: const Text('Privacy'), subtitle: const Text('Touropia stores data locally. No account or cloud connection is used.'))),
      Card(child: ListTile(leading: const Icon(Icons.info_outline, color: accent), title: const Text('About Touropia'), subtitle: const Text('Tap to read about the app'), trailing: const Icon(Icons.open_in_new), onTap: () => _showTouropiaAbout(context))),
    ],
  );
}

Future<void> _showTouropiaAbout(BuildContext context) async {
  final foreground = Theme.of(context).colorScheme.onSurface;
  await showDialog<void>(context: context, builder: (dialogContext) => AlertDialog(
    title: const Text('About Touropia'),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('WHY THIS APP IS IMPORTANT', style: TextStyle(color: accent, fontWeight: FontWeight.w800, letterSpacing: 0.5)),
      const SizedBox(height: 10),
      Text("Touropia makes tour management easier, more organized, and transparent. It helps keep track of members, deposits, shared and personal expenses, bookings, and each member's remaining balance in one place. Because all information is stored locally on your device, you can manage your tour without an internet connection or an online account.", style: TextStyle(color: foreground.withValues(alpha: .78), height: 1.5)),
      const SizedBox(height: 20), Divider(color: foreground.withValues(alpha: .18)), const SizedBox(height: 12),
      Center(child: Column(children: [const Text('Developed by Senpai (MD Ozaer)', textAlign: TextAlign.center, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)), const SizedBox(height: 5), const Text('FEC CSE', style: TextStyle(color: accent, fontWeight: FontWeight.w600)), const SizedBox(height: 10), Text('Touropia - Offline Tour Management - Version 1.0.0', textAlign: TextAlign.center, style: TextStyle(color: foreground.withValues(alpha: .48), fontSize: 11))])),
    ])),
    actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Close'))],
  ));
}

Future<void> backupDatabase(BuildContext context) async {
  try {
    final db = await Store.db;
    await db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    final source = File(p.join(await getDatabasesPath(), 'touropia.db'));
    final dir = await getTemporaryDirectory();
    final output = File(p.join(dir.path, 'touropia-backup-${DateTime.now().millisecondsSinceEpoch}.db'));
    await source.copy(output.path);
    await Share.shareXFiles([XFile(output.path, mimeType: 'application/x-sqlite3')], text: 'Touropia data backup');
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Backup failed: $e')));
  }
}

Future<void> restoreDatabase(BuildContext context) async {
  if (!await confirm(context, 'Restoring replaces all current tours and records. Continue?')) return;
  String? validationPath;
  try {
    final result = await FilePicker.platform.pickFiles(type: FileType.any, allowMultiple: false, withData: false);
    if (result == null || result.files.single.path == null) return;
    final selected = File(result.files.single.path!);
    if (!await selected.exists() || await selected.length() < 100) throw Exception('The selected file is empty or cannot be read.');

    final dbDirectory = await getDatabasesPath();
    validationPath = p.join(dbDirectory, 'touropia-restore-validation.db');
    final validationFile = File(validationPath);
    if (await validationFile.exists()) await validationFile.delete();
    await selected.copy(validationPath);

    final check = await openDatabase(validationPath, readOnly: true);
    final tables = await check.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
    final names = tables.map((row) => row['name'] as String).toSet();
    final required = {'tours', 'members', 'deposits', 'expenses', 'expense_shares', 'bookings'};
    final valid = names.containsAll(required);
    await check.close();
    if (!valid) throw Exception('This file is not a valid Touropia backup. Please choose a backup exported from Touropia.');

    final current = await Store.db;
    await current.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    await current.close();
    Store._db = null;

    final target = File(p.join(dbDirectory, 'touropia.db'));
    for (final suffix in ['', '-wal', '-shm']) {
      final oldFile = File('${target.path}$suffix');
      if (await oldFile.exists()) await oldFile.delete();
    }
    await validationFile.copy(target.path);
    await validationFile.delete();
    await AppState.instance.reload();
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Backup restored successfully.')));
  } catch (e) {
    if (validationPath != null) {
      final temp = File(validationPath);
      if (await temp.exists()) await temp.delete();
    }
    Store._db = null;
    try { await AppState.instance.reload(); } catch (_) {}
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Restore failed: $e')));
  }
}

Future<void> showTourDialog(BuildContext context) async { final name = TextEditingController(), destination = TextEditingController(); DateTime? start, end; await showDialog(context: context, builder: (c) => StatefulBuilder(builder: (c, set) => AlertDialog(title: const Text('Create a tour'), content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [TextField(controller: name, decoration: const InputDecoration(labelText: 'Tour name *')), const SizedBox(height: 14), TextField(controller: destination, decoration: const InputDecoration(labelText: 'Destination')), TextButton.icon(onPressed: () async { final d = await showDatePicker(context: c, firstDate: DateTime(2020), lastDate: DateTime(2100), initialDate: start ?? DateTime.now()); if (d != null) set(() => start = d); }, icon: const Icon(Icons.calendar_today), label: Text(start == null ? 'Start date (optional)' : 'Start: ${dateLabel(start!.toIso8601String())}')), TextButton.icon(onPressed: () async { final d = await showDatePicker(context: c, firstDate: start ?? DateTime(2020), lastDate: DateTime(2100), initialDate: end ?? start ?? DateTime.now()); if (d != null) set(() => end = d); }, icon: const Icon(Icons.event), label: Text(end == null ? 'End date (optional)' : 'End: ${dateLabel(end!.toIso8601String())}'))])), actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')), FilledButton(onPressed: () async { if (name.text.trim().isEmpty) return; await Store.createTour(name.text.trim(), destination.text.trim(), start?.toIso8601String(), end?.toIso8601String()); if (c.mounted) Navigator.pop(c); }, child: const Text('Create'))]))); }
Future<void> showMemberDialog(BuildContext context) async {
  final name = TextEditingController();
  final phone = TextEditingController();
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Add tour member'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Member name *')),
          const SizedBox(height: 14),
          TextField(controller: phone, decoration: const InputDecoration(labelText: 'Phone (optional)'), keyboardType: TextInputType.phone),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
        FilledButton(
          onPressed: () async {
            if (name.text.trim().isEmpty) return;
            await Store.addMember(name.text.trim(), phone.text.trim());
            if (dialogContext.mounted) Navigator.pop(dialogContext);
          },
          child: const Text('Save member'),
        ),
      ],
    ),
  );
  name.dispose();
  phone.dispose();
}
Future<void> showDepositDialog(BuildContext context) async {
  final members = await getMembers();
  if (members.isEmpty) {
    await showInfo(context, 'Add at least one member before recording a deposit.');
    return;
  }
  String selectedMember = members.first['id'] as String;
  final amountController = TextEditingController();
  final noteController = TextEditingController();
  DateTime selectedDate = DateTime.now();

  await showDialog<void>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        title: const Text('Record deposit'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            DropdownButtonFormField<String>(
              initialValue: selectedMember,
              items: members.map((member) => DropdownMenuItem<String>(
                value: member['id'] as String,
                child: Text(member['name'] as String),
              )).toList(),
              onChanged: (value) {
                if (value != null) setDialogState(() => selectedMember = value);
              },
              decoration: const InputDecoration(labelText: 'Member'),
            ),
            const SizedBox(height: 14), TextField(controller: amountController, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Amount (৳)')),
            const SizedBox(height: 14), TextField(controller: noteController, decoration: const InputDecoration(labelText: 'Note (optional)')),
            TextButton.icon(
              onPressed: () async {
                final picked = await showDatePicker(context: dialogContext, firstDate: DateTime(2000), lastDate: DateTime(2100), initialDate: selectedDate);
                if (picked != null) setDialogState(() => selectedDate = picked);
              },
              icon: const Icon(Icons.calendar_today),
              label: Text(dateLabel(selectedDate.toIso8601String())),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              final value = double.tryParse(amountController.text) ?? 0;
              if (value <= 0) return;
              await Store.addDeposit(selectedMember, value, selectedDate, noteController.text.trim());
              if (dialogContext.mounted) Navigator.pop(dialogContext);
            },
            child: const Text('Save deposit'),
          ),
        ],
      ),
    ),
  );
  amountController.dispose();
  noteController.dispose();
}
Future<void> showExpenseDialog(BuildContext context, bool individual) async { final ms = await getMembers(); if (ms.isEmpty) { await showInfo(context, 'Add members before recording expenses.'); return; } final title = TextEditingController(), amount = TextEditingController(), note = TextEditingController(); const categories = ['Hotel', 'Transport', 'Food', 'Boat', 'Fuel', 'Tickets', 'Shopping', 'Other']; String category = categories.first; final selected = <String>{}; if (individual) { selected.add(ms.first['id'] as String); } else { selected.addAll(ms.map((m) => m['id'] as String)); } DateTime date = DateTime.now(); await showDialog(context: context, builder: (c) => StatefulBuilder(builder: (c, set) => AlertDialog(title: Text(individual ? 'Add individual expense' : 'Add shared expense'), content: SizedBox(width: double.maxFinite, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [TextField(controller: title, decoration: const InputDecoration(labelText: 'Description *')), const SizedBox(height: 14), TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Amount (৳)')), const SizedBox(height: 14), DropdownButtonFormField<String>(value: category, items: categories.map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(), onChanged: (v) => set(() => category = v!), decoration: const InputDecoration(labelText: 'Category')), const SizedBox(height: 14), TextField(controller: note, decoration: const InputDecoration(labelText: 'Note (optional)')), TextButton.icon(onPressed: () async { final d = await showDatePicker(context: c, firstDate: DateTime(2000), lastDate: DateTime(2100), initialDate: date); if (d != null) set(() => date = d); }, icon: const Icon(Icons.calendar_today), label: Text(dateLabel(date.toIso8601String()))), const SizedBox(height: 8), Align(alignment: Alignment.centerLeft, child: Text(individual ? 'Charge to member' : 'Split equally among', style: const TextStyle(fontWeight: FontWeight.bold))), ...ms.map((m) => CheckboxListTile(dense: true, contentPadding: EdgeInsets.zero, value: selected.contains(m['id']), title: Text(m['name'] as String), onChanged: (v) => set(() { if (individual) { selected..clear(); if (v == true) selected.add(m['id'] as String); } else { if (v == true) { selected.add(m['id'] as String); } else { selected.remove(m['id']); } } }))) ]))), actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')), FilledButton(onPressed: () async { final v = double.tryParse(amount.text) ?? 0; if (title.text.trim().isEmpty || v <= 0 || selected.isEmpty) return; await Store.addExpense(title: title.text.trim(), category: category, amount: v, date: date, type: individual ? 'individual' : 'shared', note: note.text.trim(), memberIds: selected.toList()); if (c.mounted) Navigator.pop(c); }, child: const Text('Save expense'))]))); }
Future<void> showBookingDialog(BuildContext context) async { final ms = await getMembers(); if (ms.isEmpty) { await showInfo(context, 'Add members before adding a booking.'); return; } final title = TextEditingController(), amount = TextEditingController(), note = TextEditingController(); String kind = 'Hotel', status = 'Pending'; DateTime date = DateTime.now(); final selected = ms.map((m) => m['id'] as String).toList(); await showDialog(context: context, builder: (c) => StatefulBuilder(builder: (c, set) => AlertDialog(title: const Text('Add booking'), content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [TextField(controller: title, decoration: const InputDecoration(labelText: 'Booking / provider *')), const SizedBox(height: 14), DropdownButtonFormField<String>(value: kind, items: ['Hotel','Transport','Boat','Other'].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(), onChanged: (v) => set(() => kind = v!), decoration: const InputDecoration(labelText: 'Type')), const SizedBox(height: 14), TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Cost (৳)')), const SizedBox(height: 14), DropdownButtonFormField<String>(value: status, items: ['Pending','Paid'].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(), onChanged: (v) => set(() => status = v!), decoration: const InputDecoration(labelText: 'Payment status')), const SizedBox(height: 14), TextField(controller: note, decoration: const InputDecoration(labelText: 'Details')), TextButton.icon(onPressed: () async { final d = await showDatePicker(context: c, firstDate: DateTime(2000), lastDate: DateTime(2100), initialDate: date); if (d != null) set(() => date = d); }, icon: const Icon(Icons.calendar_today), label: Text(dateLabel(date.toIso8601String()))), if (status == 'Paid') Text('Paid booking will be recorded once as a shared expense across all current members.', style: TextStyle(color: Theme.of(c).colorScheme.onSurface.withValues(alpha: .60), fontSize: 12))])), actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')), FilledButton(onPressed: () async { final v = double.tryParse(amount.text) ?? 0; if (title.text.trim().isEmpty || v < 0) return; await Store.addBooking(title.text.trim(), kind, v, date, status, note.text.trim(), selected); if (c.mounted) Navigator.pop(c); }, child: const Text('Save booking'))]))); }
Future<bool> confirm(BuildContext context, String message) async => await showDialog<bool>(context: context, builder: (c) => AlertDialog(content: Text(message), actions: [TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Continue'))])) ?? false;
Future<void> showInfo(BuildContext context, String message) async { await showDialog<void>(context: context, builder: (c) => AlertDialog(content: Text(message), actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))])); }
