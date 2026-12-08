import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';

/// Model representing a user feedback report or driver verification appeal.
class FeedbackReportModel {
  final String id;
  final String userId;
  final String category;
  final String subject;
  final String message;
  final String status; // 'open' | 'resolved' | 'dismissed'
  final String? diagnosticContext;
  final String? driverId;
  final String? vehiclePlate;
  final String? documentType;
  final double? aiConfidence;
  final String? aiRejectionReason;
  final DateTime createdAt;

  const FeedbackReportModel({
    required this.id,
    required this.userId,
    required this.category,
    required this.subject,
    required this.message,
    this.status = 'open',
    this.diagnosticContext,
    this.driverId,
    this.vehiclePlate,
    this.documentType,
    this.aiConfidence,
    this.aiRejectionReason,
    required this.createdAt,
  });

  bool get isVerificationAppeal => category == 'Verification Appeal';
  bool get isResolved => status == 'resolved';

  Map<String, dynamic> toMap() {
    return {
      'userId': userId,
      'category': category,
      'subject': subject,
      'message': message,
      'status': status,
      'diagnosticContext': ?diagnosticContext,
      'driverId': ?driverId,
      'vehiclePlate': ?vehiclePlate,
      'documentType': ?documentType,
      'aiConfidence': ?aiConfidence,
      'aiRejectionReason': ?aiRejectionReason,
      'createdAt': createdAt.toIso8601String(),
    };
  }

  factory FeedbackReportModel.fromMap(Map<String, dynamic> map, String id) {
    DateTime parsedCreated = DateTime.now();
    final rawCreated = map['createdAt'];
    if (rawCreated is Timestamp) {
      parsedCreated = rawCreated.toDate();
    } else if (rawCreated is String) {
      parsedCreated = DateTime.tryParse(rawCreated) ?? DateTime.now();
    }
    return FeedbackReportModel(
      id: id,
      userId: (map['userId'] as String?) ?? '',
      category: (map['category'] as String?) ?? 'General Feedback',
      subject: (map['subject'] as String?) ?? '',
      message: (map['message'] as String?) ?? '',
      status: (map['status'] as String?) ?? 'open',
      diagnosticContext: map['diagnosticContext'] as String?,
      driverId: map['driverId'] as String?,
      vehiclePlate: map['vehiclePlate'] as String?,
      documentType: map['documentType'] as String?,
      aiConfidence: (map['aiConfidence'] as num?)?.toDouble(),
      aiRejectionReason: map['aiRejectionReason'] as String?,
      createdAt: parsedCreated,
    );
  }
}

/// Service persisting feedback reports and verification appeals to `feedback_reports`.
class FeedbackService {
  FeedbackService._();
  static final FeedbackService instance = FeedbackService._();

  final List<FeedbackReportModel> _memoryReports = [];

  List<FeedbackReportModel> get memoryReports =>
      List.unmodifiable(_memoryReports);

  FirebaseFirestore? get _firestore {
    if (Firebase.apps.isEmpty) return null;
    try {
      return FirebaseFirestore.instance;
    } catch (_) {
      return null;
    }
  }

  Future<FeedbackReportModel> submitReport({
    required String userId,
    required String category,
    required String subject,
    required String message,
    String? diagnosticContext,
    String? driverId,
    String? vehiclePlate,
    String? documentType,
    double? aiConfidence,
    String? aiRejectionReason,
  }) async {
    final now = DateTime.now();
    final fs = _firestore;
    if (fs == null) {
      final local = FeedbackReportModel(
        id: 'local_${now.millisecondsSinceEpoch}',
        userId: userId,
        category: category,
        subject: subject,
        message: message,
        status: 'open',
        diagnosticContext: diagnosticContext,
        driverId: driverId,
        vehiclePlate: vehiclePlate,
        documentType: documentType,
        aiConfidence: aiConfidence,
        aiRejectionReason: aiRejectionReason,
        createdAt: now,
      );
      _memoryReports.insert(0, local);
      return local;
    }

    final docRef = fs.collection('feedback_reports').doc();
    final payload = {
      'userId': userId,
      'category': category,
      'subject': subject,
      'message': message,
      'status': 'open',
      'diagnosticContext': ?diagnosticContext,
      'driverId': ?driverId,
      'vehiclePlate': ?vehiclePlate,
      'documentType': ?documentType,
      'aiConfidence': ?aiConfidence,
      'aiRejectionReason': ?aiRejectionReason,
      'createdAt': FieldValue.serverTimestamp(),
    };
    await docRef.set(payload);
    return FeedbackReportModel(
      id: docRef.id,
      userId: userId,
      category: category,
      subject: subject,
      message: message,
      status: 'open',
      diagnosticContext: diagnosticContext,
      driverId: driverId,
      vehiclePlate: vehiclePlate,
      documentType: documentType,
      aiConfidence: aiConfidence,
      aiRejectionReason: aiRejectionReason,
      createdAt: now,
    );
  }

  Stream<List<FeedbackReportModel>> streamAllReports() {
    final fs = _firestore;
    if (fs == null) {
      return Stream.value(List.unmodifiable(_memoryReports));
    }
    return fs
        .collection('feedback_reports')
        .orderBy('createdAt', descending: true)
        .limit(50)
        .snapshots()
        .map((snap) => snap.docs
            .map((d) => FeedbackReportModel.fromMap(d.data(), d.id))
            .toList());
  }

  Future<void> markResolved(String reportId, {String status = 'resolved'}) async {
    final fs = _firestore;
    if (fs == null) {
      final idx = _memoryReports.indexWhere((r) => r.id == reportId);
      if (idx != -1) {
        final r = _memoryReports[idx];
        _memoryReports[idx] = FeedbackReportModel(
          id: r.id,
          userId: r.userId,
          category: r.category,
          subject: r.subject,
          message: r.message,
          status: status,
          diagnosticContext: r.diagnosticContext,
          driverId: r.driverId,
          vehiclePlate: r.vehiclePlate,
          documentType: r.documentType,
          aiConfidence: r.aiConfidence,
          aiRejectionReason: r.aiRejectionReason,
          createdAt: r.createdAt,
        );
      }
      return;
    }
    await fs.collection('feedback_reports').doc(reportId).update({
      'status': status,
      'resolvedAt': FieldValue.serverTimestamp(),
    });
  }
}

/// Modal bottom sheet for submitting Feedback, Issue Reports, or Driver Verification Appeals.
class FeedbackIssueSheet extends StatefulWidget {
  final String userId;
  final String initialCategory;
  final String initialSubject;
  final String? diagnosticContext;
  final String? driverId;
  final String? vehiclePlate;
  final String? documentType;
  final double? aiConfidence;
  final String? aiRejectionReason;

  const FeedbackIssueSheet({
    super.key,
    required this.userId,
    this.initialCategory = 'General Feedback',
    this.initialSubject = '',
    this.diagnosticContext,
    this.driverId,
    this.vehiclePlate,
    this.documentType,
    this.aiConfidence,
    this.aiRejectionReason,
  });

  static Future<bool?> show(
    BuildContext context, {
    required String userId,
    String initialCategory = 'General Feedback',
    String initialSubject = '',
    String? diagnosticContext,
    String? driverId,
    String? vehiclePlate,
    String? documentType,
    double? aiConfidence,
    String? aiRejectionReason,
  }) {
    return showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => FeedbackIssueSheet(
        userId: userId,
        initialCategory: initialCategory,
        initialSubject: initialSubject,
        diagnosticContext: diagnosticContext,
        driverId: driverId,
        vehiclePlate: vehiclePlate,
        documentType: documentType,
        aiConfidence: aiConfidence,
        aiRejectionReason: aiRejectionReason,
      ),
    );
  }

  @override
  State<FeedbackIssueSheet> createState() => _FeedbackIssueSheetState();
}

class _FeedbackIssueSheetState extends State<FeedbackIssueSheet> {
  static const List<String> _categories = [
    'General Feedback',
    'Bug Report',
    'Verification Appeal',
  ];

  late String _category;
  late final TextEditingController _subjectCtrl;
  final TextEditingController _noteCtrl = TextEditingController();
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _category = _categories.contains(widget.initialCategory)
        ? widget.initialCategory
        : 'General Feedback';
    _subjectCtrl = TextEditingController(text: widget.initialSubject);
  }

  @override
  void dispose() {
    _subjectCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final subject = _subjectCtrl.text.trim();
    final note = _noteCtrl.text.trim();
    if (subject.isEmpty || note.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter a subject and brief note before submitting.'),
        ),
      );
      return;
    }

    setState(() => _submitting = true);
    try {
      await FeedbackService.instance.submitReport(
        userId: widget.userId,
        category: _category,
        subject: subject,
        message: note,
        diagnosticContext: widget.diagnosticContext,
        driverId: widget.driverId,
        vehiclePlate: widget.vehiclePlate,
        documentType: widget.documentType,
        aiConfidence: widget.aiConfidence,
        aiRejectionReason: widget.aiRejectionReason,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Submitted! Our support team will review your report shortly.'),
          backgroundColor: AppTheme.emeraldGreen,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not submit report: $e'),
          backgroundColor: AppTheme.sunsetCoral,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: c.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              _category == 'Verification Appeal'
                  ? 'Appeal Verification Decision'
                  : 'Feedback & Issue Report',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: c.textPrimary,
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _category,
              decoration: const InputDecoration(
                labelText: 'Category',
                border: OutlineInputBorder(),
              ),
              items: _categories
                  .map((cat) => DropdownMenuItem(value: cat, child: Text(cat)))
                  .toList(),
              onChanged: (v) {
                if (v != null) setState(() => _category = v);
              },
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _subjectCtrl,
              decoration: const InputDecoration(
                labelText: 'Subject',
                border: OutlineInputBorder(),
              ),
            ),
            if (widget.diagnosticContext != null &&
                widget.diagnosticContext!.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.primaryBlue.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppTheme.primaryBlue.withValues(alpha: 0.25),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Pre-filled Diagnostic Context',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.primaryBlue,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      widget.diagnosticContext!,
                      style: TextStyle(
                        fontSize: 12,
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _noteCtrl,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Your Note',
                hintText: 'Briefly explain why this document should be accepted...',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _submitting ? null : _submit,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primaryBlue,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: _submitting
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Text('Submit'),
            ),
          ],
        ),
      ),
    );
  }
}
