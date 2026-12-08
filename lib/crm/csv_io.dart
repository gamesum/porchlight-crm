import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';

import 'crm.dart';
import 'customer.dart';

/// Customers in and out as CSV. Import understands the QuoteIQ / Jobber
/// export columns (Name, First Name, Last Name, Email, Phone, Address, City,
/// State, Zip Code, Tags) and the file this exports, so a round trip works.

/// RFC 4180-ish: quoted fields, doubled quotes, commas and newlines inside
/// quotes, CRLF or LF.
List<List<String>> parseCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final f = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (quoted) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          f.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        f.write(ch);
      }
    } else if (ch == '"') {
      quoted = true;
    } else if (ch == ',') {
      row.add(f.toString());
      f.clear();
    } else if (ch == '\n' || ch == '\r') {
      if (ch == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      row.add(f.toString());
      f.clear();
      if (row.any((c) => c.trim().isNotEmpty)) rows.add(row);
      row = <String>[];
    } else {
      f.write(ch);
    }
  }
  row.add(f.toString());
  if (row.any((c) => c.trim().isNotEmpty)) rows.add(row);
  return rows;
}

String _cell(Object? v) {
  final s = '${v ?? ''}';
  return s.contains(RegExp(r'[",\n\r]')) ? '"${s.replaceAll('"', '""')}"' : s;
}

String customersCsv(List<Customer> list) {
  final d = DateFormat('MM/dd/yyyy');
  final b = StringBuffer('Name,First Name,Last Name,Email,Phone,Address,City,Stage,Source,Tags,Notes,Created Date\r\n');
  for (final c in list) {
    b.write([
      c.name, c.first, c.last, c.email, c.phone, c.address, c.city, c.stage.label,
      sourceLabel(c.channel), c.tags.join('; '), c.notes, d.format(c.createdAt),
    ].map(_cell).join(','));
    b.write('\r\n');
  }
  return b.toString();
}

/// Saves the CSV: a download in the browser, the save dialog on a phone.
Future<void> exportCustomers(List<Customer> list) async {
  final name = 'customers-${DateFormat('yyyy-MM-dd').format(DateTime.now())}.csv';
  await FilePicker.saveFile(
    fileName: name,
    type: FileType.custom,
    allowedExtensions: const ['csv'],
    bytes: Uint8List.fromList(utf8.encode(customersCsv(list))),
  );
}

/// Turns CSV rows into customers. Pure, so it can be tested.
List<Customer> customersFromCsv(String text) {
  final rows = parseCsv(text.startsWith('﻿') ? text.substring(1) : text);
  if (rows.length < 2) return [];
  final head = [for (final h in rows.first) h.trim().toLowerCase()];
  int col(List<String> names) => head.indexWhere(names.contains);
  final iName = col(['name', 'full name', 'customer', 'client name']);
  final iFirst = col(['first name', 'first']);
  final iLast = col(['last name', 'last']);
  final iEmail = col(['email', 'email address']);
  final iPhone = col(['phone', 'phone number', 'mobile', 'cell']);
  final iAddr = col(['address', 'street', 'street address', 'address 1']);
  final iCity = col(['city']);
  final iState = col(['state']);
  final iZip = col(['zip code', 'zip', 'postal code']);
  final iTags = col(['tags', 'tag']);
  final iNotes = col(['notes', 'note']);
  final iStage = col(['stage', 'status']);

  String at(List<String> r, int i) => i < 0 || i >= r.length ? '' : r[i].trim();

  final out = <Customer>[];
  for (final r in rows.skip(1)) {
    var first = at(r, iFirst), last = at(r, iLast);
    final full = at(r, iName);
    if (first.isEmpty && last.isEmpty && full.isNotEmpty) {
      final sp = full.lastIndexOf(' ');
      first = sp < 0 ? full : full.substring(0, sp);
      last = sp < 0 ? '' : full.substring(sp + 1);
    }
    final city = at(r, iCity), state = at(r, iState), zip = at(r, iZip);
    // QuoteIQ puts the whole address in one cell ("12 Main St, Sandy, Utah
    // 84092, United States"); keep the street when there is a City column.
    var addr = at(r, iAddr);
    if (city.isNotEmpty && addr.contains(',')) addr = addr.split(',').first.trim();
    final place = [
      city,
      [_stateAbbr(state), zip].where((e) => e.isNotEmpty).join(' '),
    ].where((e) => e.isNotEmpty).join(', ');
    final c = Customer(
      id: '',
      first: first,
      last: last,
      email: at(r, iEmail).toLowerCase(),
      phone: _phone(at(r, iPhone)),
      address: addr,
      city: place,
      notes: at(r, iNotes),
      source: 'other',
      stage: StageX.parse(at(r, iStage).toLowerCase()),
      tags: [
        for (final t in at(r, iTags).split(RegExp('[;,|]')))
          if (t.trim().isNotEmpty) t.trim(),
      ],
    );
    if (c.first.isEmpty && c.last.isEmpty && c.phone.isEmpty && c.email.isEmpty) continue;
    out.add(c);
  }
  return out;
}

/// The key that says two rows are the same person.
String dupeKey(Customer c) {
  if (c.hasEmail) return 'e:${c.email.toLowerCase()}';
  final d = c.phone.replaceAll(RegExp(r'\D'), '');
  if (d.length >= 10) return 'p:${d.substring(d.length - 10)}';
  return 'n:${c.name.toLowerCase()}|${c.address.toLowerCase()}';
}

/// Lets the user pick a CSV and adds everyone not already in the CRM.
/// Returns (added, skipped as duplicates), or null when nothing was picked.
Future<(int, int)?> importCustomers() async {
  final r = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: const ['csv'], withData: true);
  final bytes = r?.files.single.bytes;
  if (bytes == null) return null;
  final have = {for (final c in crm.customers.values) dupeKey(c)};
  var added = 0, skipped = 0;
  for (final c in customersFromCsv(utf8.decode(bytes, allowMalformed: true))) {
    if (!have.add(dupeKey(c))) {
      skipped++;
      continue;
    }
    if (!c.tags.contains('Imported')) c.tags.add('Imported');
    if (await crm.save(c) == null) added++;
  }
  return (added, skipped);
}

String _phone(String s) {
  var d = s.replaceAll(RegExp(r'\D'), '');
  if (d.length == 11 && d.startsWith('1')) d = d.substring(1);
  if (d.length != 10) return s;
  return '(${d.substring(0, 3)}) ${d.substring(3, 6)}-${d.substring(6)}';
}

const _states = {
  'alabama': 'AL', 'alaska': 'AK', 'arizona': 'AZ', 'arkansas': 'AR', 'california': 'CA', 'colorado': 'CO',
  'connecticut': 'CT', 'delaware': 'DE', 'florida': 'FL', 'georgia': 'GA', 'hawaii': 'HI', 'idaho': 'ID',
  'illinois': 'IL', 'indiana': 'IN', 'iowa': 'IA', 'kansas': 'KS', 'kentucky': 'KY', 'louisiana': 'LA',
  'maine': 'ME', 'maryland': 'MD', 'massachusetts': 'MA', 'michigan': 'MI', 'minnesota': 'MN',
  'mississippi': 'MS', 'missouri': 'MO', 'montana': 'MT', 'nebraska': 'NE', 'nevada': 'NV',
  'new hampshire': 'NH', 'new jersey': 'NJ', 'new mexico': 'NM', 'new york': 'NY', 'north carolina': 'NC',
  'north dakota': 'ND', 'ohio': 'OH', 'oklahoma': 'OK', 'oregon': 'OR', 'pennsylvania': 'PA',
  'rhode island': 'RI', 'south carolina': 'SC', 'south dakota': 'SD', 'tennessee': 'TN', 'texas': 'TX',
  'utah': 'UT', 'vermont': 'VT', 'virginia': 'VA', 'washington': 'WA', 'west virginia': 'WV',
  'wisconsin': 'WI', 'wyoming': 'WY',
};
String _stateAbbr(String s) => _states[s.toLowerCase()] ?? s;
