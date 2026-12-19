import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:csv/csv.dart';

import 'backup_downloader_stub.dart'
    if (dart.library.js_interop) 'backup_downloader_web.dart';

/// Describes an allowlisted column included in a backup table CSV.
class BackupFieldSpec {
  final String name;
  final String type;

  const BackupFieldSpec(this.name, this.type);

  Map<String, String> toJson() => {'name': name, 'type': type};
}

/// Describes one exported database table and its ZIP CSV filename.
class BackupTableSpec {
  final String name;
  final String fileName;
  final List<BackupFieldSpec> fields;

  const BackupTableSpec({
    required this.name,
    required this.fileName,
    required this.fields,
  });

  List<String> get columnNames => [for (final f in fields) f.name];
}

/// Verified per-table backup metrics recorded in the manifest and UI summary.
class BackupTableSummary {
  final String tableName;
  final String fileName;
  final int expectedCount;
  final int retrievedCount;
  final int csvRowCount;
  final int uniqueIdCount;

  const BackupTableSummary({
    required this.tableName,
    required this.fileName,
    required this.expectedCount,
    required this.retrievedCount,
    required this.csvRowCount,
    required this.uniqueIdCount,
  });

  Map<String, dynamic> toJson(List<BackupFieldSpec> fields) => {
    'file': fileName,
    'fields': [for (final f in fields) f.toJson()],
    'expected_count': expectedCount,
    'retrieved_count': retrievedCount,
    'csv_row_count': csvRowCount,
    'unique_id_count': uniqueIdCount,
    'counts_match':
        expectedCount == retrievedCount &&
        retrievedCount == csvRowCount &&
        uniqueIdCount == expectedCount,
  };
}

/// Final result of a completed and verified local backup export.
class BackupExportResult {
  final String archiveFileName;
  final String jobId;
  final String snapshotAt;
  final Map<String, BackupTableSummary> tableSummaries;
  final Uint8List zipBytes;

  const BackupExportResult({
    required this.archiveFileName,
    required this.jobId,
    required this.snapshotAt,
    required this.tableSummaries,
    required this.zipBytes,
  });
}

typedef BackupApiInvoker =
    Future<Map<String, dynamic>> Function(
      String action,
      Map<String, dynamic> values,
    );

typedef BackupDownloadHandler =
    Future<void> Function(String filename, Uint8List bytes);

/// Coordinates consistent server snapshots, keyset pagination, CSV/ZIP
/// generation, strict completeness/reference checks, and cleanup on failure.
class BackupExportService {
  BackupExportService._();

  static const String formatVersion = '1.0';
  static const String nullMarker = '__MAHALL_NULL__';
  static const String nullLiteralPrefix = '__MAHALL_LITERAL__:';
  static const List<int> utf8Bom = [0xEF, 0xBB, 0xBF];
  static const int defaultPageSize = 500;

  static const List<String> excludedSensitiveFields = [
    'houses.pin',
    'auth.users',
    'committee_members.credentials',
    'jwt_tokens',
    'service_role_keys',
  ];

  static const List<BackupTableSpec> tableSpecs = [
    BackupTableSpec(
      name: 'houses',
      fileName: 'houses.csv',
      fields: [
        BackupFieldSpec('id', 'uuid'),
        BackupFieldSpec('mahall_house_number', 'text'),
        BackupFieldSpec('phone_number', 'text'),
        BackupFieldSpec('is_approved', 'boolean'),
        BackupFieldSpec('status', 'text'),
        BackupFieldSpec('claimed_at', 'timestamptz'),
        BackupFieldSpec('mahall_ward_number', 'text'),
        BackupFieldSpec('locality', 'text'),
        BackupFieldSpec('created_at', 'timestamp'),
      ],
    ),
    BackupTableSpec(
      name: 'house_details',
      fileName: 'house_details.csv',
      fields: [
        BackupFieldSpec('id', 'uuid'),
        BackupFieldSpec('house_id', 'uuid'),
        BackupFieldSpec('mahall_house_number', 'text'),
        BackupFieldSpec('head_name', 'text'),
        BackupFieldSpec('father_name', 'text'),
        BackupFieldSpec('father_alive', 'boolean'),
        BackupFieldSpec('house_name', 'text'),
        BackupFieldSpec('mahall_ward_number', 'text'),
        BackupFieldSpec('locality', 'text'),
        BackupFieldSpec('phone_number', 'text'),
        BackupFieldSpec('whatsapp_number', 'text'),
        BackupFieldSpec('house_type', 'text'),
        BackupFieldSpec('ration_card_type', 'text'),
        BackupFieldSpec('created_at', 'timestamptz'),
        BackupFieldSpec('expected_member_count', 'integer'),
      ],
    ),
    BackupTableSpec(
      name: 'members',
      fileName: 'members.csv',
      fields: [
        BackupFieldSpec('id', 'uuid'),
        BackupFieldSpec('house_id', 'uuid'),
        BackupFieldSpec('full_name', 'text'),
        BackupFieldSpec('gender', 'text'),
        BackupFieldSpec('date_of_birth', 'date'),
        BackupFieldSpec('age', 'integer'),
        BackupFieldSpec('relation', 'text'),
        BackupFieldSpec('marital_status', 'text'),
        BackupFieldSpec('education', 'text'),
        BackupFieldSpec('occupation', 'text'),
        BackupFieldSpec('madrasa_education', 'text'),
        BackupFieldSpec('disease', 'text'),
        BackupFieldSpec('is_bedridden', 'boolean'),
        BackupFieldSpec('has_cancer', 'boolean'),
        BackupFieldSpec('has_kidney_disease', 'boolean'),
        BackupFieldSpec('has_disability_over_40_percent', 'boolean'),
        BackupFieldSpec('has_other_health_condition', 'boolean'),
        BackupFieldSpec('other_health_condition_details', 'text'),
        BackupFieldSpec('is_orphan_under_18', 'boolean'),
        BackupFieldSpec('blood_group', 'text'),
        BackupFieldSpec('interested_in_blood_donation', 'boolean'),
        BackupFieldSpec('remarks', 'text'),
        BackupFieldSpec('created_at', 'timestamp'),
        BackupFieldSpec('unmarried_after_30', 'text'),
        BackupFieldSpec('education_details', 'text'),
        BackupFieldSpec('education_status', 'text'),
        BackupFieldSpec('occupation_details', 'text'),
        BackupFieldSpec('wants_competitive_exam_training', 'boolean'),
      ],
    ),
    BackupTableSpec(
      name: 'household_users',
      fileName: 'household_users.csv',
      fields: [
        BackupFieldSpec('id', 'uuid'),
        BackupFieldSpec('user_id', 'uuid'),
        BackupFieldSpec('house_id', 'uuid'),
        BackupFieldSpec('created_at', 'timestamptz'),
      ],
    ),
    BackupTableSpec(
      name: 'approvals',
      fileName: 'approvals.csv',
      fields: [
        BackupFieldSpec('id', 'uuid'),
        BackupFieldSpec('house_id', 'uuid'),
        BackupFieldSpec('approved_by', 'uuid'),
        BackupFieldSpec('approver_name', 'text'),
        BackupFieldSpec('approver_role', 'text'),
        BackupFieldSpec('status', 'text'),
        BackupFieldSpec('remark', 'text'),
        BackupFieldSpec('created_at', 'timestamp'),
      ],
    ),
  ];

  /// Formats `Ramapuram_Mahall_Full_Backup_YYYYMMDD_HHmmss.zip`.
  static String buildArchiveFileName(DateTime timestamp) {
    String two(int n) => n.toString().padLeft(2, '0');
    final y = timestamp.year.toString().padLeft(4, '0');
    final m = two(timestamp.month);
    final d = two(timestamp.day);
    final hh = two(timestamp.hour);
    final mm = two(timestamp.minute);
    final ss = two(timestamp.second);
    return 'Ramapuram_Mahall_Full_Backup_$y$m${d}_$hh$mm$ss.zip';
  }

  /// Losslessly encodes SQL values for CSV:
  /// - `null` -> [nullMarker]
  /// - literal occurrences of [nullMarker] or [nullLiteralPrefix] -> escaped
  /// - `bool` -> `'true'` / `'false'`
  /// - `String` -> preserved unchanged (including `''`, commas, quotes, newlines, Malayalam)
  static String encodeCsvCell(Object? value) {
    if (value == null) return nullMarker;
    if (value is bool) return value ? 'true' : 'false';
    if (value is DateTime) return value.toIso8601String();
    final text = value is String ? value : value.toString();
    if (text == nullMarker || text.startsWith(nullLiteralPrefix)) {
      return '$nullLiteralPrefix$text';
    }
    return text;
  }

  /// Decodes a CSV cell encoded by [encodeCsvCell] back to `null` or literal text.
  static String? decodeCsvCell(String encoded) {
    if (encoded == nullMarker) return null;
    if (encoded.startsWith(nullLiteralPrefix)) {
      return encoded.substring(nullLiteralPrefix.length);
    }
    return encoded;
  }

  /// Serializes [spec] and [rows] into Excel-compatible UTF-8 BOM RFC CSV bytes
  /// and parses back the generated CSV to verify the exact row count & headers.
  static ({Uint8List bytes, int csvRowCount}) serializeAndVerifyCsv(
    BackupTableSpec spec,
    List<Map<String, dynamic>> rows,
  ) {
    final columns = spec.columnNames;
    final matrix = <List<String>>[
      columns,
      for (final row in rows)
        [for (final col in columns) encodeCsvCell(row[col])],
    ];

    final csvString = const ListToCsvConverter(
      fieldDelimiter: ',',
      textDelimiter: '"',
      textEndDelimiter: '"',
      eol: '\r\n',
    ).convert(matrix);

    final encodedTextBytes = utf8.encode(csvString);
    final allBytes = Uint8List(utf8Bom.length + encodedTextBytes.length)
      ..setRange(0, utf8Bom.length, utf8Bom)
      ..setRange(
        utf8Bom.length,
        utf8Bom.length + encodedTextBytes.length,
        encodedTextBytes,
      );

    // Strip BOM and round-trip parse to verify exact CSV row integrity.
    final decoded = utf8.decode(allBytes.sublist(utf8Bom.length));
    final parsed = const CsvToListConverter(
      fieldDelimiter: ',',
      textDelimiter: '"',
      textEndDelimiter: '"',
      eol: '\r\n',
      shouldParseNumbers: false,
    ).convert(decoded);

    if (parsed.isEmpty ||
        parsed.first.length != columns.length ||
        !_listEquals(
          [for (final cell in parsed.first) cell.toString()],
          columns,
        )) {
      throw StateError('CSV header verification failed for ${spec.fileName}.');
    }

    final csvRowCount = parsed.length - 1;
    if (csvRowCount != rows.length) {
      throw StateError(
        'CSV row count mismatch for ${spec.fileName}: '
        'expected ${rows.length}, wrote $csvRowCount.',
      );
    }

    return (bytes: allBytes, csvRowCount: csvRowCount);
  }

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static int _parseNonNegativeInt(Object? raw, String label) {
    if (raw is int && raw >= 0) return raw;
    if (raw is num && raw >= 0 && raw == raw.toInt()) return raw.toInt();
    throw StateError('Invalid count for $label: $raw');
  }

  /// Runs the end-to-end consistent backup export workflow:
  /// 1. Start consistent database snapshot.
  /// 2. Paginate through all allowlisted snapshot tables using bounded keyset pagination.
  /// 3. Verify counts, ID uniqueness, foreign-key references, CSV round-trip, and ZIP archive.
  /// 4. Complete & delete server snapshot before triggering download.
  /// 5. On any failure, abort and delete the server snapshot and never offer download.
  static Future<BackupExportResult> exportFullBackup({
    required BackupApiInvoker callApi,
    BackupDownloadHandler? downloadHandler,
    DateTime Function()? nowProvider,
    void Function(String status)? onProgress,
  }) async {
    String? jobId;
    var serverSnapshotDeleted = false;

    try {
      onProgress?.call('Creating consistent database snapshot...');
      final startRes = await callApi('export_backup', {'operation': 'start'});

      final rawJobId = startRes['job_id']?.toString().trim() ?? '';
      if (rawJobId.isEmpty) {
        throw StateError('Backup service did not return a snapshot job ID.');
      }
      jobId = rawJobId;

      final snapshotAt =
          startRes['snapshot_at']?.toString().trim() ??
          (nowProvider?.call() ?? DateTime.now()).toUtc().toIso8601String();
      final pageSizeRaw = startRes['page_size'];
      final pageSize =
          (pageSizeRaw is int && pageSizeRaw >= 1 && pageSizeRaw <= 500)
          ? pageSizeRaw
          : defaultPageSize;

      final expectedCountsRaw = startRes['expected_counts'];
      if (expectedCountsRaw is! Map) {
        throw StateError('Backup snapshot missing expected record counts.');
      }
      final expectedCounts = Map<String, dynamic>.from(expectedCountsRaw);

      final tableRows = <String, List<Map<String, dynamic>>>{};
      final summaries = <String, BackupTableSummary>{};
      final csvFiles = <String, Uint8List>{};

      for (final spec in tableSpecs) {
        final expectedCount = _parseNonNegativeInt(
          expectedCounts[spec.name],
          spec.name,
        );

        final collected = <Map<String, dynamic>>[];
        final seenIds = <String>{};
        var afterSeq = 0;
        var hasMore = true;

        onProgress?.call(
          'Downloading ${spec.name} (0 of $expectedCount)...',
        );

        while (hasMore) {
          final pageRes = await callApi('export_backup', {
            'operation': 'fetch_page',
            'job_id': jobId,
            'table': spec.name,
            'after_seq': afterSeq,
            'limit': pageSize,
          });

          final returnedTable = pageRes['table']?.toString() ?? spec.name;
          if (returnedTable != spec.name) {
            throw StateError(
              'Snapshot page table mismatch: requested ${spec.name}, got $returnedTable.',
            );
          }

          final rawPageRows = pageRes['rows'];
          if (rawPageRows is! List) {
            throw StateError('Invalid page rows returned for ${spec.name}.');
          }

          var previousPageSeq = afterSeq;
          for (final entry in rawPageRows) {
            if (entry is! Map) {
              throw StateError('Malformed snapshot row in ${spec.name}.');
            }
            final seqRaw = entry['seq'];
            final seq = seqRaw is int
                ? seqRaw
                : (seqRaw is num ? seqRaw.toInt() : -1);
            if (seq <= previousPageSeq) {
              throw StateError(
                'Pagination sequence violation in ${spec.name}: seq=$seq after $previousPageSeq.',
              );
            }
            previousPageSeq = seq;

            final rawData = entry['data'];
            if (rawData is! Map) {
              throw StateError('Malformed data payload in ${spec.name}.');
            }
            final rowMap = Map<String, dynamic>.from(rawData);

            // Defense-in-depth: houses.pin must never appear in exported rows.
            if (spec.name == 'houses' && rowMap.containsKey('pin')) {
              throw StateError(
                'Security check failed: sensitive column houses.pin appeared in snapshot.',
              );
            }

            final rowId = rowMap['id']?.toString().trim() ?? '';
            final entryRowId = entry['row_id']?.toString().trim() ?? rowId;
            if (rowId.isEmpty || rowId != entryRowId) {
              throw StateError(
                'Missing or mismatched row ID in ${spec.name} snapshot.',
              );
            }
            if (!seenIds.add(rowId)) {
              throw StateError(
                'Duplicate record ID detected in ${spec.name}: $rowId.',
              );
            }

            final normalizedRow = <String, dynamic>{};
            for (final col in spec.columnNames) {
              normalizedRow[col] = rowMap[col];
            }
            collected.add(normalizedRow);
          }

          hasMore = pageRes['has_more'] == true;
          final nextSeqRaw = pageRes['next_after_seq'];
          final nextSeq = nextSeqRaw is int
              ? nextSeqRaw
              : (nextSeqRaw is num ? nextSeqRaw.toInt() : previousPageSeq);

          if (rawPageRows.isEmpty && hasMore) {
            throw StateError(
              'Pagination stalled on ${spec.name} with has_more=true and 0 rows.',
            );
          }
          if (rawPageRows.isNotEmpty && nextSeq <= afterSeq) {
            throw StateError(
              'Pagination cursor did not advance on ${spec.name}.',
            );
          }
          afterSeq = nextSeq > previousPageSeq ? nextSeq : previousPageSeq;

          onProgress?.call(
            'Downloading ${spec.name} (${collected.length} of $expectedCount)...',
          );
        }

        if (collected.length != expectedCount) {
          throw StateError(
            'Completeness verification failed for ${spec.name}: '
            'expected $expectedCount, retrieved ${collected.length}.',
          );
        }
        if (seenIds.length != expectedCount) {
          throw StateError(
            'Unique ID verification failed for ${spec.name}: '
            'expected $expectedCount unique IDs, got ${seenIds.length}.',
          );
        }

        final csvResult = serializeAndVerifyCsv(spec, collected);
        tableRows[spec.name] = collected;
        csvFiles[spec.fileName] = csvResult.bytes;
        summaries[spec.name] = BackupTableSummary(
          tableName: spec.name,
          fileName: spec.fileName,
          expectedCount: expectedCount,
          retrievedCount: collected.length,
          csvRowCount: csvResult.csvRowCount,
          uniqueIdCount: seenIds.length,
        );
      }

      onProgress?.call('Verifying household references...');
      final nullHouseIdCounts = _verifyHouseholdReferences(tableRows);

      onProgress?.call('Generating manifest, README, and ZIP archive...');
      final exportNow = nowProvider?.call() ?? DateTime.now();
      final archiveFileName = buildArchiveFileName(exportNow);

      final manifestMap = <String, dynamic>{
        'format_version': formatVersion,
        'system': 'Ramapuram Mahall System',
        'archive_file_name': archiveFileName,
        'snapshot_job_id': jobId,
        'snapshot_at': snapshotAt,
        'export_completed_at': exportNow.toUtc().toIso8601String(),
        'completion_status': 'verified_complete',
        'null_encoding': {
          'marker': nullMarker,
          'literal_escape_prefix': nullLiteralPrefix,
          'empty_string_representation': 'Empty string ("")',
          'csv_encoding': 'UTF-8 with BOM',
          'line_ending': 'CRLF (\\r\\n)',
          'description':
              'SQL NULL values are encoded as $nullMarker. Literal values matching '
              '$nullMarker or starting with $nullLiteralPrefix are prefixed with '
              '$nullLiteralPrefix for lossless round-trip recovery. Empty text remains empty.',
        },
        'excluded_sensitive_fields': excludedSensitiveFields,
        'reference_integrity': {
          'all_household_references_valid': true,
          'null_house_id_counts': nullHouseIdCounts,
        },
        'tables': {
          for (final spec in tableSpecs)
            spec.name: summaries[spec.name]!.toJson(spec.fields),
        },
      };

      final manifestBytes = Uint8List.fromList(
        utf8.encode(const JsonEncoder.withIndent('  ').convert(manifestMap)),
      );
      final readmeBytes = Uint8List.fromList(
        utf8.encode(_buildReadmeText(archiveFileName, snapshotAt, summaries)),
      );

      final archive = Archive();
      for (final spec in tableSpecs) {
        final bytes = csvFiles[spec.fileName]!;
        archive.addFile(ArchiveFile.bytes(spec.fileName, bytes));
      }
      archive.addFile(ArchiveFile.bytes('manifest.json', manifestBytes));
      archive.addFile(ArchiveFile.bytes('README.txt', readmeBytes));

      final encodedZip = ZipEncoder().encode(archive);
      final zipBytes = Uint8List.fromList(encodedZip);
      if (zipBytes.isEmpty) {
        throw StateError('Generated ZIP archive is empty.');
      }

      // Verify encoded ZIP can be decoded with all 7 expected entries before cleanup & download.
      final verifiedZip = ZipDecoder().decodeBytes(zipBytes);
      final expectedZipNames = <String>{
        for (final spec in tableSpecs) spec.fileName,
        'manifest.json',
        'README.txt',
      };
      final actualZipNames = {for (final f in verifiedZip.files) f.name};
      if (!expectedZipNames.every(actualZipNames.contains)) {
        throw StateError('ZIP archive verification failed: missing entries.');
      }

      onProgress?.call('Cleaning up temporary server snapshot...');
      final completeRes = await callApi('export_backup', {
        'operation': 'complete',
        'job_id': jobId,
      });
      if (completeRes['completed'] != true) {
        throw StateError('Backup snapshot finalization failed.');
      }
      serverSnapshotDeleted = true;

      onProgress?.call('Starting ZIP download...');
      final effectiveDownloader = downloadHandler ?? triggerBackupArchiveDownload;
      await effectiveDownloader(archiveFileName, zipBytes);

      return BackupExportResult(
        archiveFileName: archiveFileName,
        jobId: jobId,
        snapshotAt: snapshotAt,
        tableSummaries: summaries,
        zipBytes: zipBytes,
      );
    } catch (_) {
      if (jobId != null && !serverSnapshotDeleted) {
        try {
          await callApi('export_backup', {
            'operation': 'abort',
            'job_id': jobId,
          });
        } catch (_) {
          // Best-effort cleanup; expired snapshots are also purged server-side.
        }
      }
      rethrow;
    }
  }

  static Map<String, int> _verifyHouseholdReferences(
    Map<String, List<Map<String, dynamic>>> tableRows,
  ) {
    final houses = tableRows['houses'] ?? const [];
    final houseIds = <String>{};
    for (final h in houses) {
      final id = h['id']?.toString().trim() ?? '';
      if (id.isEmpty) {
        throw StateError('Integrity check failed: house record missing id.');
      }
      houseIds.add(id);
    }

    final nullCounts = <String, int>{
      'house_details': 0,
      'members': 0,
      'approvals': 0,
    };

    for (final childTable in const ['house_details', 'members', 'approvals']) {
      for (final row in tableRows[childTable] ?? const []) {
        final rawHouseId = row['house_id'];
        if (rawHouseId == null) {
          nullCounts[childTable] = (nullCounts[childTable] ?? 0) + 1;
          continue;
        }
        final houseId = rawHouseId.toString().trim();
        if (houseId.isEmpty) {
          nullCounts[childTable] = (nullCounts[childTable] ?? 0) + 1;
          continue;
        }
        if (!houseIds.contains(houseId)) {
          throw StateError(
            'Reference integrity check failed: $childTable(${row['id']}) '
            'references missing house_id $houseId.',
          );
        }
      }
    }

    for (final hu in tableRows['household_users'] ?? const []) {
      final houseId = hu['house_id']?.toString().trim() ?? '';
      final userId = hu['user_id']?.toString().trim() ?? '';
      if (userId.isEmpty) {
        throw StateError(
          'Reference integrity check failed: household_users(${hu['id']}) missing user_id.',
        );
      }
      if (houseId.isEmpty || !houseIds.contains(houseId)) {
        throw StateError(
          'Reference integrity check failed: household_users(${hu['id']}) '
          'references missing house_id $houseId.',
        );
      }
    }

    return nullCounts;
  }

  static String _buildReadmeText(
    String archiveFileName,
    String snapshotAt,
    Map<String, BackupTableSummary> summaries,
  ) {
    return '''
RAMAPURAM MAHALL SYSTEM — FULL STRUCTURED BACKUP
================================================
Archive: $archiveFileName
Snapshot timestamp (UTC): $snapshotAt
Format version: $formatVersion

SENSITIVE DATA NOTICE
---------------------
This backup contains sensitive personal, contact, and medical/health
information. Store this archive securely (e.g., encrypted storage) and
do NOT upload or share it through unencrypted email, messaging apps,
or public folders.

Authentication secrets (houses.pin, auth.users, passwords, JWTs, and
service-role keys) are intentionally excluded from this backup.

INCLUDED FILES & RECORD COUNTS
------------------------------
- houses.csv: ${summaries['houses']?.csvRowCount ?? 0} rows
- house_details.csv: ${summaries['house_details']?.csvRowCount ?? 0} rows
- members.csv: ${summaries['members']?.csvRowCount ?? 0} rows
- household_users.csv: ${summaries['household_users']?.csvRowCount ?? 0} rows
- approvals.csv: ${summaries['approvals']?.csvRowCount ?? 0} rows
- manifest.json: Machine-readable schema, counts, and verification summary
- README.txt: This guide

HOW THE TABLES RELATE
---------------------
- houses.id is the primary UUID key for each Mahall household.
- house_details.house_id references houses.id (one or more rows per house).
- members.house_id references houses.id (family members belonging to a house).
- household_users.house_id references houses.id (owner mapping to user_id).
- approvals.house_id references houses.id (committee approval audit history).

NULL & SPECIAL VALUE ENCODING
-----------------------------
- SQL NULL is encoded distinctly as: $nullMarker
- Empty strings remain empty text (""), distinct from SQL NULL.
- Any original text equal to "$nullMarker" or starting with
  "$nullLiteralPrefix" is prefixed with "$nullLiteralPrefix" so original
  values remain 100% recoverable.
- Booleans are exported as "true" or "false" (or $nullMarker when NULL).
- Dates are ISO-8601 (YYYY-MM-DD); timestamps are ISO-8601.
- Original field values are NOT silently altered.

OPENING CSV FILES SAFELY IN MICROSOFT EXCEL
-------------------------------------------
Do NOT simply double-click CSV files if you need exact IDs, phone numbers,
dates, Malayalam text, or literal text preserved without reformatting:

1. Open a blank workbook in Microsoft Excel.
2. Go to: Data -> Get Data -> From File -> From Text/CSV
   (or Data -> From Text/CSV).
3. Select the CSV file (e.g., members.csv).
4. Set File Origin to: 65001: Unicode (UTF-8).
5. Set Delimiter to: Comma.
6. Set Data Type Detection to: Do not detect data types
   (or choose "Transform Data" and set every column type to Text).
7. Click Load.

Importing columns as Text preserves phone numbers, house numbers,
Malayalam Unicode characters, multiline remarks, and prevents Excel from
reinterpreting leading zeroes or formula-like characters (=, +, -, @).
''';
  }
}
