import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/colors.dart';
import '../utils/health_utils.dart';
import '../services/pdf_service.dart';
import '../widgets/app_card.dart';
import 'package:url_launcher/url_launcher.dart';


class TeleConsultationChatScreen extends StatefulWidget {
  const TeleConsultationChatScreen({super.key});

  @override
  State<TeleConsultationChatScreen> createState() => _TeleConsultationChatScreenState();
}

class _TeleConsultationChatScreenState extends State<TeleConsultationChatScreen> {
  final _supabase = Supabase.instance.client;
  final _messageController = TextEditingController();
  final _scrollController = ScrollController();
  
  String? _receiverId;
  String? _receiverName;
  String? _receiverRole;
  
  String? _myId;
  String? _myRole;
  
  bool _isLoading = true;
  bool _isSending = false;
  List<Map<String, dynamic>> _messages = [];
  List<Map<String, dynamic>> _chatPartners = [];
  
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _myId = _supabase.auth.currentUser?.id;
    _determineMyRole().then((_) {
      _loadInitialData();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final args = ModalRoute.of(context)?.settings.arguments as Map<String, dynamic>?;
    if (args != null) {
      _receiverId = args['receiverId'] as String?;
      _receiverName = args['receiverName'] as String?;
      _receiverRole = args['receiverRole'] as String?;
    }
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _messageController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _determineMyRole() async {
    if (_myId == null) return;
    try {
      final res = await _supabase.from('profiles').select('role').eq('id', _myId!).maybeSingle();
      if (res != null) {
        setState(() {
          _myRole = res['role']?.toString();
        });
      }
    } catch (_) {}
  }

  Future<void> _loadInitialData() async {
    if (_receiverId != null) {
      // Direct thread mode
      await _loadMessages();
      _pollTimer = Timer.periodic(const Duration(seconds: 3), (timer) {
        _loadMessages(silent: true);
      });
    } else {
      // Inbox list mode
      await _loadChatPartners();
    }
  }

  Future<void> _loadChatPartners() async {
    setState(() => _isLoading = true);
    try {
      final user = _supabase.auth.currentUser;
      if (user == null) return;

      // Find all unique users I've messaged or who messaged me
      final sentRes = await _supabase.from('tele_chat_messages').select('receiver_id').eq('sender_id', user.id);
      final recvRes = await _supabase.from('tele_chat_messages').select('sender_id').eq('receiver_id', user.id);

      final uniqueIds = <String>{};
      for (final r in sentRes) {
        uniqueIds.add(r['receiver_id'] as String);
      }
      for (final r in recvRes) {
        uniqueIds.add(r['sender_id'] as String);
      }

      // If patient, also show their appointed dentists to start chat
      if (_myRole == 'patient') {
        final apts = await _supabase.from('appointments').select('dentist_id').eq('patient_id', user.id);
        for (final a in apts) {
          if (a['dentist_id'] != null) {
            uniqueIds.add(a['dentist_id'] as String);
          }
        }
      } else if (_myRole == 'dentist') {
        // If dentist, show their appointed patients
        final apts = await _supabase.from('appointments').select('patient_id').eq('dentist_id', user.id);
        for (final a in apts) {
          if (a['patient_id'] != null) {
            uniqueIds.add(a['patient_id'] as String);
          }
        }
      }

      if (uniqueIds.isEmpty) {
        setState(() {
          _chatPartners = [];
          _isLoading = false;
        });
        return;
      }

      final profiles = await _supabase
          .from('profiles')
          .select('id, full_name, role, phone')
          .inFilter('id', uniqueIds.toList());

      setState(() {
        _chatPartners = List<Map<String, dynamic>>.from(profiles);
        _isLoading = false;
      });
    } catch (_) {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _loadMessages({bool silent = false}) async {
    if (_myId == null || _receiverId == null) return;
    if (!silent) setState(() => _isLoading = true);

    try {
      final res = await _supabase
          .from('tele_chat_messages')
          .select()
          .or('and(sender_id.eq.$_myId,receiver_id.eq.$_receiverId),and(sender_id.eq.$_receiverId,receiver_id.eq.$_myId)')
          .order('created_at', ascending: true);

      final newMessages = List<Map<String, dynamic>>.from(res);
      final hasNew = newMessages.length != _messages.length;

      setState(() {
        _messages = newMessages;
        _isLoading = false;
      });

      if (hasNew) {
        _scrollToBottom();
      }
    } catch (_) {
      if (!silent) setState(() => _isLoading = false);
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendMessage({String? reportType, String? reportId, String? customText}) async {
    final text = customText ?? _messageController.text.trim();
    if (text.isEmpty && reportId == null) return;

    setState(() => _isSending = true);
    try {
      await _supabase.from('tele_chat_messages').insert({
        'sender_id': _myId,
        'receiver_id': _receiverId,
        'message': text.isNotEmpty ? text : 'Shared a medical record',
        'report_type': reportType ?? 'none',
        'report_id': reportId,
      });

      _messageController.clear();
      await _loadMessages(silent: true);
      _scrollToBottom();
      
      // Auto notification to receiver
      await _sendInAppNotification(
        _receiverId!,
        _myRole == 'dentist' ? 'Message from Dr. $_receiverName' : 'Message from patient',
        text.isNotEmpty ? text : 'Shared a diagnostic report.',
      );
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Failed to send message'), backgroundColor: AppColors.error),
      );
    } finally {
      setState(() => _isSending = false);
    }
  }

  Future<void> _sendInAppNotification(String targetUid, String title, String body) async {
    try {
      await _supabase.from('notifications').insert({
        'user_id': targetUid,
        'title': title,
        'body': body,
        'type': 'message',
        'is_read': false,
      });
    } catch (_) {}
  }

  void _showReportShareSheet() async {
    if (_myRole != 'patient') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Only patients can share diagnostic scans.')),
      );
      return;
    }

    setState(() => _isLoading = true);
    List<Map<String, dynamic>> scans = [];
    List<Map<String, dynamic>> symptoms = [];

    try {
      final scanRows = await _supabase.from('scan_history').select().eq('user_id', _myId!).order('scanned_at', ascending: false);
      scans = List<Map<String, dynamic>>.from(scanRows);
      
      final symRows = await _supabase.from('symptom_history').select().eq('user_id', _myId!).order('checked_at', ascending: false);
      symptoms = List<Map<String, dynamic>>.from(symRows);
    } catch (_) {}

    setState(() => _isLoading = false);

    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => Container(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Share Diagnostic Report', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: AppColors.textDark)),
            const SizedBox(height: 16),
            Expanded(
              child: ListView(
                children: [
                  if (scans.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text('AI Scans', style: TextStyle(fontWeight: FontWeight.bold, color: AppColors.patient)),
                    ),
                    ...scans.map((scan) {
                      final disease = HealthUtils.diseaseFromScan(scan);
                      final date = scan['scanned_at']?.toString().substring(0, 10) ?? '';
                      return ListTile(
                        leading: const Icon(Icons.camera_alt, color: AppColors.patient),
                        title: Text(disease),
                        subtitle: Text('Scan Date: $date'),
                        onTap: () {
                          Navigator.pop(ctx);
                          _sendMessage(
                            reportType: 'scan',
                            reportId: scan['id']?.toString(),
                            customText: 'Patient shared an AI Scan Report: $disease',
                          );
                        },
                      );
                    }),
                  ],
                  if (symptoms.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text('Symptom Checkers', style: TextStyle(fontWeight: FontWeight.bold, color: AppColors.patient)),
                    ),
                    ...symptoms.map((sym) {
                      final disease = HealthUtils.diseaseFromSymptom(sym);
                      final date = sym['checked_at']?.toString().substring(0, 10) ?? '';
                      return ListTile(
                        leading: const Icon(Icons.psychology, color: AppColors.patient),
                        title: Text(disease),
                        subtitle: Text('Checked Date: $date'),
                        onTap: () {
                          Navigator.pop(ctx);
                          _sendMessage(
                            reportType: 'symptom',
                            reportId: sym['id']?.toString(),
                            customText: 'Patient shared a Symptom checker report: $disease',
                          );
                        },
                      );
                    }),
                  ],
                  if (scans.isEmpty && symptoms.isEmpty)
                    const Center(child: Padding(
                      padding: EdgeInsets.all(20),
                      child: Text('No diagnostic history to share', style: TextStyle(color: AppColors.textLight)),
                    )),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _viewSharedReport(String type, String reportId) async {
    setState(() => _isLoading = true);
    try {
      if (type == 'scan') {
        final res = await _supabase.from('scan_history').select().eq('id', reportId).single();
        final scan = Map<String, dynamic>.from(res);
        final disease = HealthUtils.diseaseFromScan(scan);
        final risk = HealthUtils.riskFromDisease(disease);
        
        if (!mounted) return;
        setState(() => _isLoading = false);

        showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
          builder: (ctx) => Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(children: [Icon(Icons.camera_alt, color: AppColors.patient), SizedBox(width: 8), Text('Shared Scan Report', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))]),
                const SizedBox(height: 12),
                Text('Date: ${scan['scanned_at']?.toString().substring(0, 10) ?? ''}'),
                Text('Scan Type: ${scan['scan_type'] ?? 'oral'}'),
                Text('AI Diagnosis: $disease'),
                Text('Confidence: ${((scan['confidence_score'] as num?)?.toDouble() ?? 0) * 100}%'),
                if (scan['affected_area'] != null) Text('Affected Area: ${scan['affected_area']}%'),
                Text('Risk Assessment: $risk'),
                const SizedBox(height: 8),
                Text('AI notes: ${HealthUtils.scanAiNotes(scan)}', style: const TextStyle(color: AppColors.textLight)),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(backgroundColor: AppColors.patient),
                    onPressed: () => PdfService.generateScanReport(
                      context: context,
                      result: {
                        'disease': disease,
                        'confidence': ((scan['confidence_score'] as num?)?.toDouble() ?? 0) * 100,
                        'affected_area': scan['affected_area'] ?? 0,
                        'recommendation': HealthUtils.scanAiNotes(scan),
                        'gemini_report': scan['ai_notes'],
                        'risk_level': risk,
                      },
                      scanType: scan['scan_type']?.toString() ?? 'oral',
                      patientName: 'Patient Report',
                    ),
                    icon: const Icon(Icons.download, color: Colors.white),
                    label: const Text('Download Report PDF', style: TextStyle(color: Colors.white)),
                  ),
                ),
              ],
            ),
          ),
        );
      } else if (type == 'symptom') {
        final res = await _supabase.from('symptom_history').select().eq('id', reportId).single();
        final sym = Map<String, dynamic>.from(res);
        final disease = HealthUtils.diseaseFromSymptom(sym);
        
        if (!mounted) return;
        setState(() => _isLoading = false);

        showModalBottomSheet(
          context: context,
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
          builder: (ctx) => Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(children: [Icon(Icons.psychology, color: AppColors.patient), SizedBox(width: 8), Text('Shared Symptom Report', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))]),
                const SizedBox(height: 12),
                Text('Condition Found: $disease'),
                Text('Confidence Score: ${((sym['confidence_score'] as num?)?.toDouble() ?? 0) * 100}%'),
                const SizedBox(height: 8),
                Text('AI Notes: ${HealthUtils.symptomAiNotes(sym)}', style: const TextStyle(color: AppColors.textLight)),
              ],
            ),
          ),
        );
      }
    } catch (_) {
      setState(() => _isLoading = false);
    }
  }

  void _startVideoCall() async {
    if (_myId == null || _receiverId == null) return;
    final ids = [_myId!, _receiverId!]..sort();
    final roomHash = ids.join('_');
    final roomName = 'OralVision_Consultation_$roomHash';
    final url = Uri.parse('https://meet.jit.si/$roomName');

    try {
      final user = _supabase.auth.currentUser;
      if (user != null) {
        final callMessage = '📹 I started a video consultation. Click the video icon in the top right or click this link to join: https://meet.jit.si/$roomName';
        await _supabase.from('tele_chat_messages').insert({
          'sender_id': user.id,
          'receiver_id': _receiverId!,
          'message': callMessage,
        });
        _messageController.clear();
        _loadMessages(silent: true);
      }
    } catch (_) {}

    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    } else {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open video consultation link.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeThemeColor = _myRole == 'dentist' ? AppColors.dentist : AppColors.patient;

    if (_receiverId == null) {
      return Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(
          backgroundColor: activeThemeColor,
          title: const Text('Tele-Consultation Inbox', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          iconTheme: const IconThemeData(color: Colors.white),
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : _chatPartners.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.chat_bubble_outline, size: 70, color: AppColors.textLight.withOpacity(0.4)),
                        const SizedBox(height: 12),
                        const Text('No active chats. Start chat from doctor/patient details!', style: TextStyle(color: AppColors.textLight)),
                      ],
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: _chatPartners.length,
                    itemBuilder: (ctx, idx) {
                      final partner = _chatPartners[idx];
                      final name = partner['full_name'] ?? 'User';
                      final isDoc = partner['role'] == 'dentist';
                      return Container(
                        margin: const EdgeInsets.only(bottom: 10),
                        child: AppCard(
                          onTap: () {
                            Navigator.pushReplacementNamed(
                              context,
                              '/tele-chat',
                              arguments: {
                                'receiverId': partner['id'],
                                'receiverName': name,
                                'receiverRole': partner['role'],
                              },
                            );
                          },
                          child: ListTile(
                            leading: CircleAvatar(
                              backgroundColor: (isDoc ? AppColors.dentist : AppColors.patient).withOpacity(0.15),
                              child: Text(name[0].toUpperCase(), style: TextStyle(color: isDoc ? AppColors.dentist : AppColors.patient, fontWeight: FontWeight.bold)),
                            ),
                            title: Text(isDoc ? 'Dr. $name' : name, style: const TextStyle(fontWeight: FontWeight.bold)),
                            subtitle: Text(isDoc ? 'Dentist Specialist' : 'Patient'),
                            trailing: const Icon(Icons.chevron_right, color: AppColors.textLight),
                          ),
                        ),
                      );
                    },
                  ),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: activeThemeColor,
        title: Row(
          children: [
            CircleAvatar(
              backgroundColor: Colors.white,
              radius: 16,
              child: Text(_receiverName?[0].toUpperCase() ?? 'U', style: TextStyle(color: activeThemeColor, fontWeight: FontWeight.bold, fontSize: 14)),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_receiverRole == 'dentist' ? 'Dr. $_receiverName' : '$_receiverName', style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold), overflow: TextOverflow.ellipsis),
                  Text(_receiverRole == 'dentist' ? 'Dental Consultant' : 'Patient', style: const TextStyle(color: Colors.white70, fontSize: 11)),
                ],
              ),
            ),
          ],
        ),
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          IconButton(
            icon: const Icon(Icons.video_call, color: Colors.white, size: 28),
            tooltip: 'Start Video Consultation',
            onPressed: _startVideoCall,
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: [
          if (_isLoading)
            const Padding(
              padding: EdgeInsets.all(8.0),
              child: LinearProgressIndicator(),
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () => _loadMessages(silent: false),
              child: ListView.builder(
                controller: _scrollController,
                padding: const EdgeInsets.all(16),
                itemCount: _messages.length,
                itemBuilder: (ctx, i) {
                  final msg = _messages[i];
                  final isMe = msg['sender_id'] == _myId;
                  final hasReport = msg['report_type'] != null && msg['report_type'] != 'none';
                  
                  return Align(
                    alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(12),
                      constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.8),
                      decoration: BoxDecoration(
                        color: isMe ? activeThemeColor : Colors.white,
                        borderRadius: BorderRadius.only(
                          topLeft: const Radius.circular(16),
                          topRight: const Radius.circular(16),
                          bottomLeft: Radius.circular(isMe ? 16 : 0),
                          bottomRight: Radius.circular(isMe ? 0 : 16),
                        ),
                        boxShadow: [BoxShadow(color: Colors.grey.withOpacity(0.1), blurRadius: 4, offset: const Offset(0, 2))],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            msg['message'] ?? '',
                            style: TextStyle(color: isMe ? Colors.white : AppColors.textDark, fontSize: 14),
                          ),
                          if (hasReport) ...[
                            const SizedBox(height: 10),
                            GestureDetector(
                              onTap: () => _viewSharedReport(msg['report_type'].toString(), msg['report_id'].toString()),
                              child: Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: isMe ? Colors.white.withOpacity(0.2) : AppColors.patientSurface,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      msg['report_type'] == 'scan' ? Icons.camera_alt : Icons.psychology,
                                      color: isMe ? Colors.white : AppColors.patient,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            msg['report_type'] == 'scan' ? 'View AI Scan Report' : 'View Symptom Report',
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 12,
                                              color: isMe ? Colors.white : AppColors.patientDark,
                                            ),
                                          ),
                                          Text(
                                            'Tap to inspect diagnosis & scores',
                                            style: TextStyle(
                                              fontSize: 10,
                                              color: isMe ? Colors.white70 : AppColors.textLight,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Icon(
                                      Icons.open_in_new,
                                      size: 16,
                                      color: isMe ? Colors.white : AppColors.patient,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          if (_isSending)
            const Padding(
              padding: EdgeInsets.all(8.0),
              child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
            ),
          Container(
            padding: const EdgeInsets.all(10),
            color: Colors.white,
            child: Row(
              children: [
                if (_myRole == 'patient')
                  IconButton(
                    icon: const Icon(Icons.add_circle_outline, color: AppColors.patient, size: 28),
                    onPressed: _showReportShareSheet,
                    tooltip: 'Share dental scans',
                  ),
                Expanded(
                  child: TextField(
                    controller: _messageController,
                    decoration: InputDecoration(
                      hintText: 'Type your message...',
                      filled: true,
                      fillColor: AppColors.background,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    ),
                    onSubmitted: (_) => _sendMessage(),
                  ),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: () => _sendMessage(),
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: activeThemeColor, shape: BoxShape.circle),
                    child: const Icon(Icons.send, color: Colors.white, size: 20),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
