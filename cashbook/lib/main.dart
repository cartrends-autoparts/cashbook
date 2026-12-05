import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:extension_google_sign_in_as_googleapis_auth/extension_google_sign_in_as_googleapis_auth.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:googleapis/sheets/v4.dart' as sheets;
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

final gsi = GoogleSignIn(scopes: ['https://www.googleapis.com/auth/drive.file']);
final money = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);

class Entry {
  String id, category, note;
  DateTime date;
  bool isIn;
  double amount;
  Entry(this.id, this.date, this.isIn, this.amount, this.category, this.note);
  List<String> toRow() => [id, date.toIso8601String(), isIn ? 'IN' : 'OUT', '$amount', category, note];
  factory Entry.fromRow(List r) => Entry('${r[0]}', DateTime.parse('${r[1]}'), '${r[2]}' == 'IN',
      double.tryParse('${r[3]}') ?? 0, r.length > 4 ? '${r[4]}' : '', r.length > 5 ? '${r[5]}' : '');
}

class Store extends ChangeNotifier {
  late SharedPreferences prefs;
  String? email;
  List<Entry> entries = [];
  String status = '';
  bool ready = false;

  Future<void> init() async {
    prefs = await SharedPreferences.getInstance();
    try {
      final u = await gsi.signInSilently();
      if (u != null) await _loggedIn(u);
    } catch (_) {}
    ready = true;
    notifyListeners();
  }

  Future<void> signIn() async {
    try {
      final u = await gsi.signIn();
      if (u != null) await _loggedIn(u);
    } catch (e) {
      status = 'Login failed: $e';
      notifyListeners();
    }
  }

  Future<void> signOut() async {
    await gsi.signOut();
    email = null;
    entries = [];
    notifyListeners();
  }

  Future<void> _loggedIn(GoogleSignInAccount u) async {
    email = u.email;
    final raw = prefs.getString('entries_$email');
    entries = raw == null ? [] : (jsonDecode(raw) as List).map((e) => Entry.fromRow(e)).toList();
    notifyListeners();
    await sync();
  }

  void _saveLocal() {
    prefs.setString('entries_$email', jsonEncode(entries.map((e) => e.toRow()).toList()));
    entries.sort((a, b) => b.date.compareTo(a.date));
    notifyListeners();
  }

  Future<void> add(Entry e) async { entries.add(e); _saveLocal(); await sync(); }
  Future<void> remove(Entry e) async { entries.removeWhere((x) => x.id == e.id); _saveLocal(); await sync(removed: true); }

  Future<void> sync({bool removed = false}) async {
    status = 'Syncing...';
    notifyListeners();
    try {
      final c = await gsi.authenticatedClient();
      if (c == null) throw 'auth';
      final d = drive.DriveApi(c);
      final s = sheets.SheetsApi(c);
      var id = prefs.getString('sid_$email');
      if (id == null) {
        final r = await d.files.list(q: "name='CashBook Data' and trashed=false");
        if (r.files != null && r.files!.isNotEmpty) {
          id = r.files!.first.id;
        } else {
          final n = await s.spreadsheets.create(sheets.Spreadsheet(
              properties: sheets.SpreadsheetProperties(title: 'CashBook Data')));
          id = n.spreadsheetId;
        }
        prefs.setString('sid_$email', id!);
      }
      if (!removed) {
        final got = await s.spreadsheets.values.get(id, 'Sheet1!A2:F');
        final have = entries.map((e) => e.id).toSet();
        for (final r in got.values ?? []) {
          if (r.length >= 4 && !have.contains('${r[0]}')) entries.add(Entry.fromRow(r));
        }
        entries.sort((a, b) => b.date.compareTo(a.date));
        prefs.setString('entries_$email', jsonEncode(entries.map((e) => e.toRow()).toList()));
      }
      final rows = <List<Object?>>[
        ['ID', 'Date', 'Type', 'Amount', 'Category', 'Note'],
        ...entries.map((e) => e.toRow())
      ];
      await s.spreadsheets.values.clear(sheets.ClearValuesRequest(), id, 'Sheet1!A:F');
      await s.spreadsheets.values.update(sheets.ValueRange(values: rows), id, 'Sheet1!A1',
          valueInputOption: 'RAW');
      status = 'Backup done ✓';
    } catch (e) {
      status = 'Offline - baad me sync hoga';
    }
    notifyListeners();
  }
}

final store = Store();

void main() {
  runApp(const CashBookApp());
  store.init();
}

class CashBookApp extends StatelessWidget {
  const CashBookApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Cash Book',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
        home: ListenableBuilder(
          listenable: store,
          builder: (_, __) => !store.ready
              ? const Scaffold(body: Center(child: CircularProgressIndicator()))
              : store.email == null ? const LoginPage() : const HomePage(),
        ),
      );
}

class LoginPage extends StatelessWidget {
  const LoginPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.account_balance_wallet, size: 90, color: Colors.teal),
              const SizedBox(height: 12),
              const Text('Cash Book', style: TextStyle(fontSize: 32, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              const Text('Roz ka hisaab, Google Sheet me safe backup',
                  textAlign: TextAlign.center),
              const SizedBox(height: 32),
              FilledButton.icon(
                  onPressed: store.signIn,
                  icon: const Icon(Icons.login),
                  label: const Padding(
                      padding: EdgeInsets.all(12), child: Text('Google se Login karein'))),
              if (store.status.isNotEmpty)
                Padding(padding: const EdgeInsets.only(top: 16), child: Text(store.status)),
            ]),
          ),
        ),
      );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int tab = 0;

  void addDialog(bool isIn) {
    final amt = TextEditingController(), cat = TextEditingController(), note = TextEditingController();
    DateTime date = DateTime.now();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => Padding(
          padding: EdgeInsets.fromLTRB(20, 20, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(isIn ? 'Cash In (Aamdani)' : 'Cash Out (Kharcha)',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold,
                    color: isIn ? Colors.green : Colors.red)),
            TextField(controller: amt, autofocus: true, keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Amount (₹)')),
            TextField(controller: cat,
                decoration: const InputDecoration(labelText: 'Category (jaise Khana, Petrol)')),
            TextField(controller: note, decoration: const InputDecoration(labelText: 'Note')),
            const SizedBox(height: 8),
            Row(children: [
              TextButton.icon(
                  onPressed: () async {
                    final p = await showDatePicker(context: ctx, initialDate: date,
                        firstDate: DateTime(2020), lastDate: DateTime.now());
                    if (p != null) set(() => date = p);
                  },
                  icon: const Icon(Icons.calendar_today),
                  label: Text(DateFormat('dd MMM yyyy').format(date))),
              const Spacer(),
              FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: isIn ? Colors.green : Colors.red),
                  onPressed: () {
                    final a = double.tryParse(amt.text);
                    if (a == null || a <= 0) return;
                    store.add(Entry(DateTime.now().microsecondsSinceEpoch.toString(), date, isIn, a,
                        cat.text.trim().isEmpty ? 'Other' : cat.text.trim(), note.text.trim()));
                    Navigator.pop(ctx);
                  },
                  child: const Text('Save')),
            ]),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (_, __) {
        final es = store.entries;
        final tin = es.where((e) => e.isIn).fold(0.0, (a, e) => a + e.amount);
        final tout = es.where((e) => !e.isIn).fold(0.0, (a, e) => a + e.amount);
        return Scaffold(
          appBar: AppBar(
            title: Text(tab == 0 ? 'Cash Book' : 'Reports'),
            actions: [
              IconButton(icon: const Icon(Icons.sync), tooltip: 'Backup now', onPressed: store.sync),
              IconButton(
                  icon: const Icon(Icons.logout),
                  onPressed: () => showDialog(
                      context: context,
                      builder: (c) => AlertDialog(
                            title: const Text('Logout?'),
                            content: const Text('Data aapki Google Sheet me safe hai. Dobara login par wapas aa jayega.'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
                              TextButton(
                                  onPressed: () { Navigator.pop(c); store.signOut(); },
                                  child: const Text('Logout')),
                            ],
                          ))),
            ],
          ),
          body: tab == 0 ? home(es, tin, tout) : reports(es),
          bottomNavigationBar: NavigationBar(
            selectedIndex: tab,
            onDestinationSelected: (i) => setState(() => tab = i),
            destinations: const [
              NavigationDestination(icon: Icon(Icons.list_alt), label: 'Entries'),
              NavigationDestination(icon: Icon(Icons.pie_chart), label: 'Reports'),
            ],
          ),
          floatingActionButton: tab != 0 ? null : Row(mainAxisSize: MainAxisSize.min, children: [
            FloatingActionButton.extended(
                heroTag: 'in', backgroundColor: Colors.green, foregroundColor: Colors.white,
                onPressed: () => addDialog(true), icon: const Icon(Icons.add), label: const Text('Cash In')),
            const SizedBox(width: 12),
            FloatingActionButton.extended(
                heroTag: 'out', backgroundColor: Colors.red, foregroundColor: Colors.white,
                onPressed: () => addDialog(false), icon: const Icon(Icons.remove), label: const Text('Cash Out')),
          ]),
          floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
        );
      },
    );
  }

  Widget home(List<Entry> es, double tin, double tout) => Column(children: [
        Card(
          margin: const EdgeInsets.all(12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              const Text('Balance'),
              Text(money.format(tin - tout),
                  style: TextStyle(fontSize: 34, fontWeight: FontWeight.bold,
                      color: tin - tout >= 0 ? Colors.green : Colors.red)),
              const SizedBox(height: 8),
              Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                Text('In: ${money.format(tin)}', style: const TextStyle(color: Colors.green)),
                Text('Out: ${money.format(tout)}', style: const TextStyle(color: Colors.red)),
              ]),
              const SizedBox(height: 6),
              Text(store.status, style: const TextStyle(fontSize: 12, color: Colors.grey)),
            ]),
          ),
        ),
        Expanded(
          child: es.isEmpty
              ? const Center(child: Text('Abhi koi entry nahi. Neeche se Cash In / Out dabayein.'))
              : ListView.builder(
                  padding: const EdgeInsets.only(bottom: 90),
                  itemCount: es.length,
                  itemBuilder: (_, i) {
                    final e = es[i];
                    return Dismissible(
                      key: ValueKey(e.id),
                      background: Container(color: Colors.red),
                      onDismissed: (_) => store.remove(e),
                      child: ListTile(
                        leading: CircleAvatar(
                            backgroundColor: e.isIn ? Colors.green.shade100 : Colors.red.shade100,
                            child: Icon(e.isIn ? Icons.arrow_downward : Icons.arrow_upward,
                                color: e.isIn ? Colors.green : Colors.red)),
                        title: Text(e.category),
                        subtitle: Text('${DateFormat('dd MMM yyyy').format(e.date)}${e.note.isEmpty ? '' : ' • ${e.note}'}'),
                        trailing: Text('${e.isIn ? '+' : '-'}${money.format(e.amount)}',
                            style: TextStyle(fontWeight: FontWeight.bold,
                                color: e.isIn ? Colors.green : Colors.red)),
                      ),
                    );
                  }),
        ),
      ]);

  Widget reports(List<Entry> es) {
    final now = DateTime.now();
    double sum(bool In, bool Function(DateTime) f) =>
        es.where((e) => e.isIn == In && f(e.date)).fold(0.0, (a, e) => a + e.amount);
    bool today(DateTime d) => d.year == now.year && d.month == now.month && d.day == now.day;
    bool month(DateTime d) => d.year == now.year && d.month == now.month;
    final cats = <String, double>{};
    for (final e in es.where((e) => !e.isIn && month(e.date))) {
      cats[e.category] = (cats[e.category] ?? 0) + e.amount;
    }
    final sorted = cats.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final total = cats.values.fold(0.0, (a, b) => a + b);
    return ListView(padding: const EdgeInsets.all(12), children: [
      Card(child: ListTile(title: const Text('Aaj'),
          subtitle: Text('In ${money.format(sum(true, today))}  |  Out ${money.format(sum(false, today))}'))),
      Card(child: ListTile(title: Text('Is mahine (${DateFormat('MMM yyyy').format(now)})'),
          subtitle: Text('In ${money.format(sum(true, month))}  |  Out ${money.format(sum(false, month))}'))),
      const Padding(padding: EdgeInsets.all(8),
          child: Text('Is mahine ka kharcha (category-wise)', style: TextStyle(fontWeight: FontWeight.bold))),
      if (sorted.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('Koi kharcha nahi.')),
      for (final c in sorted)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [Text(c.key), Text(money.format(c.value))]),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: total == 0 ? 0 : c.value / total, minHeight: 8,
                borderRadius: BorderRadius.circular(4)),
          ]),
        ),
    ]);
  }
}
