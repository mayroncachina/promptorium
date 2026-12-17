import 'dart:convert';
import 'dart:io';

import 'package:promptorium/core/process/platform_process.dart' show whichCommand;

/// A GitLab project simulated behind `glab` for the issues (SPEC-116):
/// `which`, `glab auth status`, and the `glab api` endpoints the client
/// uses (project, issues, closed_by, notes, labels, milestones, users).
/// Nothing reaches GitLab.
class FakeGlab {
  FakeGlab({
    this.hasGlab = true,
    this.authed = true,
    this.issuesEnabled = true,
    this.project = 'ana/lojas/loja-da-ana',
    this.hostname = 'gitlab.com',
    this.defaultBranch = 'main',
  });

  bool hasGlab;
  bool authed;
  bool issuesEnabled;
  String project;
  String hostname;
  String defaultBranch;
  bool offline = false;

  /// `glab auth status` of glab 1.36 with an OAuth token: "Invalid token
  /// provided", exit 0, while the API answers.
  bool staleAuthStatus = false;
  int nextNumber = 12;
  int _nextId = 5000;

  final issues = <int, Map<String, Object?>>{};
  final notes = <int, List<Map<String, Object?>>>{};

  /// The MRs of `closed_by`, by issue.
  final closedBy = <int, List<Map<String, Object?>>>{};
  final labels = <Map<String, Object?>>[
    {'name': 'bug', 'color': '#d73a4a'},
    {'name': 'enhancement', 'color': '#a2eeef'},
  ];
  final milestones = <Map<String, Object?>>[
    {'id': 1, 'title': '0.3.0', 'state': 'active'},
  ];

  final calls = <(String, List<String>)>[];

  /// The bodies read from `-F field=@file` (the file is gone afterwards).
  final fileFields = <String, String>{};

  Iterable<List<String>> get glabCalls => [
    for (final c in calls)
      if (c.$1 == 'glab') c.$2,
  ];

  Iterable<String> get endpoints => [
    for (final a in glabCalls)
      if (a.first == 'api') a[1],
  ];

  Map<String, Object?> add(
    int iid,
    String title, {
    String description = '',
    String state = 'opened',
    List<String> labels = const [],
    String? milestone,
    String? closedAt,
    String? closedBy,
  }) => issues[iid] = {
    'iid': iid,
    'title': title,
    'description': description,
    'state': state,
    'labels': labels,
    'milestone': milestone == null ? null : {'title': milestone},
    'assignees': [
      {'username': 'ana'},
    ],
    'web_url': 'https://$hostname/$project/-/issues/$iid',
    'created_at': '2026-11-01T10:00:00Z',
    'updated_at': '2026-11-10T10:00:00Z',
    'closed_at': closedAt,
    'closed_by': closedBy == null ? null : {'username': closedBy},
  };

  Future<ProcessResult> call(
    String exe,
    List<String> args, {
    String? workingDirectory,
  }) async {
    calls.add((exe, args));
    ProcessResult ok(Object? out) =>
        ProcessResult(1, 0, out is String ? out : jsonEncode(out), '');
    ProcessResult fail(String err) => ProcessResult(1, 1, '', err);
    if (exe == whichCommand) return hasGlab ? ok('/usr/bin/glab\n') : fail('');
    if (exe != 'glab') return ok('');
    if (!hasGlab) throw const ProcessException('glab', []);
    if (offline) return fail('dial tcp: lookup $hostname: no such host');
    if (args.take(2).join(' ') == 'auth status') {
      if (staleAuthStatus) {
        return ProcessResult(
          1,
          0,
          '',
          '$hostname\n  ✓ Logged in to $hostname as ana (config)\n'
              '  ✓ Token: ****\n  ! Invalid token provided\n',
        );
      }
      return authed
          ? ProcessResult(
              1,
              0,
              '',
              '$hostname\n  ✓ Logged in to $hostname as ana (config)\n',
            )
          : fail(
              '$hostname\n  x $hostname: api call failed: 401 Unauthorized\n'
              '  ! No token provided. Run glab auth login',
            );
    }
    if (args.first != 'api') return ok('');
    if (!authed) return fail('glab: 401 Unauthorized (HTTP 401)');
    final endpoint = args[1];
    final fields = <String, String>{};
    for (var i = 2; i < args.length - 1; i++) {
      if (args[i] == '-f' || args[i] == '-F') {
        final kv = args[i + 1];
        final k = kv.substring(0, kv.indexOf('='));
        var v = kv.substring(kv.indexOf('=') + 1);
        if (args[i] == '-F' && v.startsWith('@')) {
          v = File(v.substring(1)).readAsStringSync();
          fileFields[k] = v;
        }
        fields[k] = v;
      }
    }
    final method = args.contains('-X')
        ? args[args.indexOf('-X') + 1]
        : (fields.isEmpty ? 'GET' : 'POST');
    final include = args.contains('--include');
    final uri = Uri.parse(endpoint);
    final seg = uri.pathSegments;
    final q = uri.queryParametersAll;
    String? one(String k) => q[k]?.firstOrNull;

    if (seg.length == 1 && seg[0] == 'user') return ok({'id': 7});
    if (seg.length == 1 && seg[0] == 'users') {
      return ok([
        {'id': 8, 'username': one('username')},
      ]);
    }
    if (seg.isEmpty || seg[0] != 'projects' || seg[1] != project) {
      return fail('glab: 404 Project Not Found (HTTP 404)');
    }
    final rest = seg.skip(2).toList();
    if (rest.isEmpty) {
      return ok({
        'path_with_namespace': project,
        'issues_enabled': issuesEnabled,
        'default_branch': defaultBranch,
      });
    }
    switch (rest) {
      case ['issues'] when method == 'POST':
        final n = nextNumber++;
        final m = milestones
            .where((x) => '${x['id']}' == fields['milestone_id'])
            .firstOrNull;
        add(
          n,
          fields['title']!,
          description: fields['description'] ?? '',
          labels: (fields['labels'] ?? '')
              .split(',')
              .where((s) => s.isNotEmpty)
              .toList(),
          milestone: m?['title'] as String?,
        );
        return ok(issues[n]);
      case ['issues']:
        var all = issues.values.toList();
        if (q['iids[]'] case final iids?) {
          all = all.where((i) => iids.contains('${i['iid']}')).toList();
        }
        if (one('state') case final s? when s != 'all') {
          all = all.where((i) => i['state'] == s).toList();
        }
        if (one('labels') case final l?) {
          all = all
              .where(
                (i) => l
                    .split(',')
                    .every((x) => (i['labels'] as List).contains(x)),
              )
              .toList();
        }
        if (one('search') case final s?) {
          all = all
              .where(
                (i) => '${i['title']} ${i['description']}'
                    .toLowerCase()
                    .contains(s.toLowerCase()),
              )
              .toList();
        }
        all.sort((a, b) => (b['iid'] as int) - (a['iid'] as int));
        final per = int.tryParse(one('per_page') ?? '') ?? 20;
        final page = int.tryParse(one('page') ?? '') ?? 1;
        final rows = all.skip((page - 1) * per).take(per).toList();
        if (!include) return ok(rows);
        final next = page * per < all.length ? '${page + 1}' : '';
        return ok(
          'HTTP/2.0 200 OK\r\nContent-Type: application/json\r\n'
          'X-Total: ${all.length}\r\nX-Next-Page: $next\r\n\r\n'
          '${jsonEncode(rows)}',
        );
      case ['issues', final n, 'closed_by']:
        return ok(closedBy[int.parse(n)] ?? const []);
      case ['issues', final n, 'notes'] when method == 'POST':
        final c = {'id': _nextId++, 'body': fields['body'], 'system': false};
        notes.putIfAbsent(int.parse(n), () => []).add(c);
        return ok(c);
      case ['issues', final n, 'notes']:
        final list = [...?notes[int.parse(n)]];
        if (one('sort') == 'desc') {
          return ok(list.reversed.toList());
        }
        return ok(list);
      case ['issues', final n, 'notes', final id] when method == 'PUT':
        for (final c in notes[int.parse(n)] ?? const <Map<String, Object?>>[]) {
          if ('${c['id']}' == id) c['body'] = fields['body'];
        }
        return ok({'id': int.parse(id)});
      case ['issues', final n] when method == 'PUT':
        final i = issues[int.parse(n)];
        if (i == null) return fail('glab: 404 Not Found (HTTP 404)');
        if (fields['description'] case final d?) i['description'] = d;
        return ok(i);
      case ['issues', final n]:
        final i = issues[int.tryParse(n) ?? -1];
        return i == null ? fail('glab: 404 Not Found (HTTP 404)') : ok(i);
      case ['labels'] when method == 'POST':
        if (labels.any((l) => l['name'] == fields['name'])) {
          return fail('glab: 409 Label already exists (HTTP 409)');
        }
        labels.add({'name': fields['name'], 'color': fields['color']});
        return ok(labels.last);
      case ['labels']:
        return ok(labels);
      case ['milestones'] when method == 'POST':
        final m = {
          'id': milestones.length + 1,
          'title': fields['title'],
          'state': 'active',
        };
        milestones.add(m);
        return ok(m);
      case ['milestones']:
        return ok([
          for (final m in milestones)
            if (one('title') == null || m['title'] == one('title')) m,
        ]);
      case ['users']:
        return ok([
          {'username': 'ana'},
          {'username': 'lucas'},
        ]);
    }
    return fail('glab: 404 Not Found (HTTP 404)');
  }
}
