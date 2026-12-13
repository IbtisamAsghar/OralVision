import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/colors.dart';
import '../services/pdf_service.dart';
import 'package:url_launcher/url_launcher.dart';


class PatientAppointmentsScreen extends StatefulWidget {
  const PatientAppointmentsScreen({super.key});

  @override
  State<PatientAppointmentsScreen> createState() =>
      _PatientAppointmentsScreenState();
}

class _PatientAppointmentsScreenState extends State<PatientAppointmentsScreen>
    with SingleTickerProviderStateMixin {
  final _supabase = Supabase.instance.client;
  List<Map<String, dynamic>> _upcoming = [];
  List<Map<String, dynamic>> _past = [];
  bool _isLoading = true;
  String? _error;
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _loadAppointments();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadAppointments() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final user = _supabase.auth.currentUser;
      if (user == null) {
        setState(() {
          _error = 'Please log in to view appointments.';
          _isLoading = false;
        });
        return;
      }

      List rows;
      try {
        rows = await _supabase
            .from('appointments')
            .select('*, profiles!appointments_dentist_id_fkey(full_name, phone)')
            .eq('patient_id', user.id)
            .order('appointment_date', ascending: true);
      } catch (_) {
        rows = await _supabase
            .from('appointments')
            .select()
            .eq('patient_id', user.id)
            .order('appointment_date', ascending: true);
      }

      final dentistIds = rows
          .map((r) => r['dentist_id'] as String?)
          .whereType<String>()
          .toSet()
          .toList();

      final dentistProfileMap = <String, Map<String, dynamic>>{};
      if (dentistIds.isNotEmpty) {
        try {
          final profiles = await _supabase
              .from('profiles')
              .select('id, full_name, phone')
              .inFilter('id', dentistIds);
          for (final p in profiles as List) {
            dentistProfileMap[p['id'] as String] =
                Map<String, dynamic>.from(p);
          }
        } catch (_) {}

        try {
          final dpRows = await _supabase
              .from('dentist_profiles')
              .select('user_id, clinic_name, specialization')
              .inFilter('user_id', dentistIds);
          for (final dp in dpRows as List) {
            final id = dp['user_id'] as String;
            dentistProfileMap.putIfAbsent(id, () => {});
            dentistProfileMap[id]!.addAll(Map<String, dynamic>.from(dp));
          }
        } catch (_) {}
      }

      // Fetch billing history to find paid appointments
      final paidAptIds = <String>{};
      try {
        final bills = await _supabase
            .from('billing_history')
            .select('appointment_id')
            .eq('patient_id', user.id)
            .eq('status', 'paid');
        for (final b in bills as List) {
          if (b['appointment_id'] != null) {
            paidAptIds.add(b['appointment_id'] as String);
          }
        }
      } catch (_) {}

      final today = DateTime.now();
      final upcoming = <Map<String, dynamic>>[];
      final past = <Map<String, dynamic>>[];

      for (final row in rows) {
        final map = Map<String, dynamic>.from(row);
        final aptId = map['id'] as String;
        map['_is_paid'] = paidAptIds.contains(aptId);

        final dentistId = map['dentist_id'] as String?;
        if (dentistId != null && dentistProfileMap.containsKey(dentistId)) {
          map['_dentist'] = dentistProfileMap[dentistId];
        }
        final dateStr = map['appointment_date']?.toString() ?? '';
        final timeStr = map['appointment_time']?.toString() ?? '';
        final dt = _parseAppointmentDateTime(dateStr, timeStr);
        if (dt != null && dt.isBefore(today) && map['status'] != 'pending') {
          past.add(map);
        } else if (map['status'] == 'cancelled') {
          past.add(map);
        } else {
          upcoming.add(map);
        }
      }

      upcoming.sort((a, b) {
        final da = _parseAppointmentDateTime(
          a['appointment_date']?.toString() ?? '',
          a['appointment_time']?.toString() ?? '',
        );
        final db = _parseAppointmentDateTime(
          b['appointment_date']?.toString() ?? '',
          b['appointment_time']?.toString() ?? '',
        );
        if (da == null || db == null) return 0;
        return da.compareTo(db);
      });

      past.sort((a, b) {
        final da = _parseAppointmentDateTime(
          a['appointment_date']?.toString() ?? '',
          a['appointment_time']?.toString() ?? '',
        );
        final db = _parseAppointmentDateTime(
          b['appointment_date']?.toString() ?? '',
          b['appointment_time']?.toString() ?? '',
        );
        if (da == null || db == null) return 0;
        return db.compareTo(da);
      });

      setState(() {
        _upcoming = upcoming;
        _past = past;
        _isLoading = false;
      });
    } catch (e) {
      setState(() {
        _error = 'Could not load appointments. Pull to refresh.';
        _isLoading = false;
      });
    }
  }

  DateTime? _parseAppointmentDateTime(String dateStr, String timeStr) {
    if (dateStr.length < 10 || timeStr.isEmpty) return null;
    final dateParts = dateStr.substring(0, 10).split('-');
    if (dateParts.length != 3) return null;
    final parts = timeStr.split(' ');
    if (parts.length != 2) return null;
    final timeParts = parts[0].split(':');
    if (timeParts.length != 2) return null;
    var hour = int.tryParse(timeParts[0]) ?? 0;
    final minute = int.tryParse(timeParts[1]) ?? 0;
    final period = parts[1].toUpperCase();
    if (period == 'PM' && hour != 12) hour += 12;
    if (period == 'AM' && hour == 12) hour = 0;
    return DateTime(
      int.parse(dateParts[0]),
      int.parse(dateParts[1]),
      int.parse(dateParts[2]),
      hour,
      minute,
    );
  }

  Future<void> _cancelAppointment(String id) async {
    try {
      await _supabase
          .from('appointments')
          .update({'status': 'cancelled'})
          .eq('id', id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Appointment cancelled'),
          backgroundColor: AppColors.patient,
        ),
      );
      _loadAppointments();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to cancel: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  void _joinVideoCall(Map<String, dynamic> apt) async {
    final patientId = apt['patient_id'] as String?;
    final dentistId = apt['dentist_id'] as String?;
    if (patientId == null || dentistId == null) return;

    final ids = [patientId, dentistId]..sort();
    final roomHash = ids.join('_');
    final roomName = 'OralVision_Consultation_$roomHash';

    final url = Uri.parse('https://meet.jit.si/$roomName');
    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    } else {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open video consultation link.')),
      );
    }
  }


  String _dentistName(Map<String, dynamic> apt) {
    final profile = apt['profiles'];
    if (profile is Map && profile['full_name'] != null) {
      return profile['full_name'].toString();
    }
    final cached = apt['_dentist'];
    if (cached is Map && cached['full_name'] != null) {
      return cached['full_name'].toString();
    }
    return 'Dentist';
  }

  String _clinicName(Map<String, dynamic> apt) {
    final cached = apt['_dentist'];
    if (cached is Map && cached['clinic_name'] != null) {
      return cached['clinic_name'].toString();
    }
    return 'Dental Clinic';
  }

  Color _statusColor(String? status) {
    switch (status) {
      case 'confirmed':
        return AppColors.patient;
      case 'completed':
        return Colors.green;
      case 'cancelled':
        return Colors.grey;
      default:
        return Colors.orange;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.patientBg,
      appBar: AppBar(
        backgroundColor: AppColors.patientDark,
        elevation: 0,
        title: const Text(
          'My Appointments',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        iconTheme: const IconThemeData(color: Colors.white),
        bottom: TabBar(
          controller: _tabController,
          indicatorColor: Colors.white,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white60,
          tabs: [
            Tab(text: 'Upcoming (${_upcoming.length})'),
            Tab(text: 'Past (${_past.length})'),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: AppColors.patient,
        onPressed: () =>
            Navigator.pushNamed(context, '/book-appointment').then((_) {
          _loadAppointments();
        }),
        icon: const Icon(Icons.add, color: Colors.white),
        label: const Text('Book New', style: TextStyle(color: Colors.white)),
      ),
      body: _isLoading
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.patient))
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.error_outline,
                            size: 48, color: AppColors.error),
                        const SizedBox(height: 12),
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        ElevatedButton(
                          onPressed: _loadAppointments,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.patient,
                          ),
                          child: const Text('Retry',
                              style: TextStyle(color: Colors.white)),
                        ),
                      ],
                    ),
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _loadAppointments,
                  color: AppColors.patient,
                  child: TabBarView(
                    controller: _tabController,
                    children: [
                      _buildList(_upcoming, upcoming: true),
                      _buildList(_past, upcoming: false),
                    ],
                  ),
                ),
    );
  }

  Widget _buildList(List<Map<String, dynamic>> items, {required bool upcoming}) {
    if (items.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          SizedBox(
            height: MediaQuery.of(context).size.height * 0.4,
            child: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    upcoming ? Icons.event_available : Icons.history,
                    size: 48,
                    color: AppColors.textLight,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    upcoming
                        ? 'No upcoming appointments'
                        : 'No past appointments',
                    style: const TextStyle(color: AppColors.textLight),
                  ),
                  if (upcoming) ...[
                    const SizedBox(height: 16),
                    ElevatedButton.icon(
                      onPressed: () => Navigator.pushNamed(
                        context,
                        '/book-appointment',
                      ).then((_) => _loadAppointments()),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.patient,
                      ),
                      icon: const Icon(Icons.add, color: Colors.white),
                      label: const Text('Book Appointment',
                          style: TextStyle(color: Colors.white)),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      );
    }

    return ListView.builder(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final apt = items[i];
        final status = apt['status']?.toString() ?? 'pending';
        final date = apt['appointment_date']?.toString().substring(0, 10) ?? '';
        final time = apt['appointment_time']?.toString() ?? '';
        final isVideo = (apt['appointment_type'] == 'video' || (apt['notes']?.toString() ?? '').contains('[Video Consultation]'));
        final dentistName = _dentistName(apt);
        final clinic = _clinicName(apt);
        final rawNotes = apt['notes']?.toString() ?? '';
        final cleanNotes = rawNotes.replaceAll('[Video Consultation]', '').replaceAll('[In-Person]', '').trim();

        return Container(
          margin: const EdgeInsets.only(bottom: 16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.05),
                blurRadius: 16,
                offset: const Offset(0, 4),
              ),
            ],
            border: Border.all(
              color: isVideo ? const Color(0xFF0EA5E9).withValues(alpha: 0.2) : AppColors.patient.withValues(alpha: 0.2),
              width: 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Top Header with Subtle Background Accent
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: isVideo
                      ? const Color(0xFF0EA5E9).withValues(alpha: 0.05)
                      : AppColors.patient.withValues(alpha: 0.04),
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: isVideo ? const Color(0xFF0EA5E9) : AppColors.patient,
                          width: 1.5,
                        ),
                      ),
                      child: CircleAvatar(
                        radius: 20,
                        backgroundColor: isVideo
                            ? const Color(0xFF0EA5E9).withValues(alpha: 0.15)
                            : AppColors.patient.withValues(alpha: 0.15),
                        child: Text(
                          dentistName.isNotEmpty ? dentistName[0].toUpperCase() : 'D',
                          style: TextStyle(
                            color: isVideo ? const Color(0xFF0EA5E9) : AppColors.patient,
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Dr. $dentistName',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: AppColors.textDark,
                            ),
                          ),
                          Text(
                            clinic,
                            style: const TextStyle(
                              color: AppColors.textLight,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Status Pill
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: _statusColor(status).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: _statusColor(status).withValues(alpha: 0.4),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: _statusColor(status),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            status[0].toUpperCase() + status.substring(1),
                            style: TextStyle(
                              color: _statusColor(status),
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              const Divider(height: 1, thickness: 1, color: Color(0xFFF1F5F9)),

              // Middle Content Body
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Badges Row (Consultation Mode + Payment Status)
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        // Mode Badge
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: isVideo ? const Color(0xFF0EA5E9).withValues(alpha: 0.1) : AppColors.patient.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                isVideo ? Icons.video_call : Icons.local_hospital,
                                size: 14,
                                color: isVideo ? const Color(0xFF0EA5E9) : AppColors.patient,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                isVideo ? 'Video Consultation' : 'In-Person Visit',
                                style: TextStyle(
                                  color: isVideo ? const Color(0xFF0EA5E9) : AppColors.patient,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (status == 'confirmed')
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: (apt['_is_paid'] == true ? Colors.green : Colors.amber.shade800).withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  apt['_is_paid'] == true ? Icons.check_circle : Icons.error_outline,
                                  size: 14,
                                  color: apt['_is_paid'] == true ? Colors.green : Colors.amber.shade800,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  apt['_is_paid'] == true ? 'Fee Paid' : 'Fee Pending',
                                  style: TextStyle(
                                    color: apt['_is_paid'] == true ? Colors.green : Colors.amber.shade800,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // Date & Time Box
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.calendar_today, size: 16, color: AppColors.patient),
                          const SizedBox(width: 8),
                          Text(
                            date,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppColors.textDark),
                          ),
                          const Spacer(),
                          const Icon(Icons.access_time, size: 16, color: AppColors.patient),
                          const SizedBox(width: 6),
                          Text(
                            time,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: AppColors.textDark),
                          ),
                        ],
                      ),
                    ),

                    if (cleanNotes.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50.withValues(alpha: 0.5),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.amber.shade200),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.notes, size: 14, color: Colors.amber.shade900),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                cleanNotes,
                                style: TextStyle(fontSize: 12, color: Colors.amber.shade900),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              // Action Buttons Bottom Bar
              if (upcoming && status != 'cancelled' && status != 'completed') ...[
                const Divider(height: 1, thickness: 1, color: Color(0xFFF1F5F9)),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  child: Column(
                    children: [
                      if (status == 'confirmed') ...[
                        Row(
                          children: [
                            if (isVideo)
                              Expanded(
                                child: ElevatedButton.icon(
                                  onPressed: () => _joinVideoCall(apt),
                                  icon: const Icon(Icons.video_call, size: 18, color: Colors.white),
                                  label: const Text('Join Video Call', style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: const Color(0xFF0EA5E9),
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                    padding: const EdgeInsets.symmetric(vertical: 10),
                                  ),
                                ),
                              ),
                            if (isVideo && apt['_is_paid'] != true) const SizedBox(width: 8),
                            if (apt['_is_paid'] != true)
                              Expanded(
                                child: ElevatedButton.icon(
                                  onPressed: () => _showPaymentCheckoutSheet(apt),
                                  icon: const Icon(Icons.payment, size: 18, color: Colors.white),
                                  label: const Text('Pay Fee', style: TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.bold)),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: AppColors.patient,
                                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                    padding: const EdgeInsets.symmetric(vertical: 10),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                      ],
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          onPressed: () => _confirmCancel(apt['id'].toString()),
                          icon: const Icon(Icons.cancel_outlined, color: AppColors.error, size: 16),
                          label: const Text('Cancel Appointment', style: TextStyle(color: AppColors.error, fontSize: 12, fontWeight: FontWeight.bold)),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  void _confirmCancel(String id) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cancel Appointment?'),
        content: const Text(
          'Are you sure you want to cancel this appointment?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Keep'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () {
              Navigator.pop(ctx);
              _cancelAppointment(id);
            },
            child: const Text('Cancel', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  void _showPaymentCheckoutSheet(Map<String, dynamic> apt) {
    String paymentCategory = 'card'; // 'card' or 'local'
    String localProvider = 'EasyPaisa'; // 'EasyPaisa', 'JazzCash', 'Bank'

    final cardNameController = TextEditingController();
    final cardNumberController = TextEditingController();
    final expiryController = TextEditingController();
    final cvvController = TextEditingController();

    final senderNumberController = TextEditingController();
    final trxIdController = TextEditingController();

    bool processing = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final dentistName = _dentistName(apt);
          final clinic = _clinicName(apt);

          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              20,
              20,
              20,
              MediaQuery.of(ctx).viewInsets.bottom + 20,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Payment Checkout',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: AppColors.textDark,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                Text(
                  'Consultation with Dr. $dentistName ($clinic)',
                  style: const TextStyle(color: AppColors.textLight, fontSize: 12),
                ),
                const SizedBox(height: 12),

                // Amount Pill
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.patient.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.patient.withValues(alpha: 0.2)),
                  ),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Total Payable Amount:',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: AppColors.patientDark,
                          fontSize: 13,
                        ),
                      ),
                      Text(
                        'PKR 1500.00',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 18,
                          color: AppColors.patientDark,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // Payment Category Selection Tabs
                const Text(
                  'Choose Payment Category',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: GestureDetector(
                        onTap: () => setSheetState(() => paymentCategory = 'card'),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: paymentCategory == 'card' ? AppColors.patient : Colors.grey.shade300,
                              width: paymentCategory == 'card' ? 2 : 1,
                            ),
                            borderRadius: BorderRadius.circular(12),
                            color: paymentCategory == 'card' ? AppColors.patient.withValues(alpha: 0.08) : Colors.white,
                          ),
                          child: Column(
                            children: [
                              Icon(
                                Icons.credit_card,
                                color: paymentCategory == 'card' ? AppColors.patient : Colors.grey,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Visa / Mastercard',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: paymentCategory == 'card' ? AppColors.patient : AppColors.textDark,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: GestureDetector(
                        onTap: () => setSheetState(() => paymentCategory = 'local'),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: paymentCategory == 'local' ? AppColors.patient : Colors.grey.shade300,
                              width: paymentCategory == 'local' ? 2 : 1,
                            ),
                            borderRadius: BorderRadius.circular(12),
                            color: paymentCategory == 'local' ? AppColors.patient.withValues(alpha: 0.08) : Colors.white,
                          ),
                          child: Column(
                            children: [
                              Icon(
                                Icons.account_balance_wallet,
                                color: paymentCategory == 'local' ? AppColors.patient : Colors.grey,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'EasyPaisa / JazzCash',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: paymentCategory == 'local' ? AppColors.patient : AppColors.textDark,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Category 1: Visa / Mastercard Form
                if (paymentCategory == 'card') ...[
                  const Text('Card Information', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                  const SizedBox(height: 8),
                  TextField(
                    controller: cardNameController,
                    decoration: InputDecoration(
                      labelText: 'Cardholder Name',
                      hintText: 'e.g. John Doe',
                      prefixIcon: const Icon(Icons.person_outline),
                      filled: true,
                      fillColor: const Color(0xFFF8FAFC),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: cardNumberController,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: 'Card Number',
                      hintText: '4111 2222 3333 4444',
                      prefixIcon: const Icon(Icons.credit_card),
                      suffixIcon: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.payment, color: Colors.blue),
                          SizedBox(width: 6),
                        ],
                      ),
                      filled: true,
                      fillColor: const Color(0xFFF8FAFC),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: expiryController,
                          keyboardType: TextInputType.datetime,
                          decoration: InputDecoration(
                            labelText: 'Expiry Date',
                            hintText: 'MM/YY',
                            prefixIcon: const Icon(Icons.calendar_today, size: 18),
                            filled: true,
                            fillColor: const Color(0xFFF8FAFC),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: cvvController,
                          keyboardType: TextInputType.number,
                          obscureText: true,
                          decoration: InputDecoration(
                            labelText: 'CVV Code',
                            hintText: '123',
                            prefixIcon: const Icon(Icons.lock_outline, size: 18),
                            filled: true,
                            fillColor: const Color(0xFFF8FAFC),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],

                // Category 2: EasyPaisa / JazzCash / Bank Transfer Form
                if (paymentCategory == 'local') ...[
                  const Text('Select Mobile Wallet / Bank', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: FilterChip(
                          selected: localProvider == 'EasyPaisa',
                          label: const Text('EasyPaisa'),
                          avatar: const Icon(Icons.phone_android, size: 16, color: Colors.green),
                          selectedColor: Colors.green.withValues(alpha: 0.2),
                          onSelected: (_) => setSheetState(() => localProvider = 'EasyPaisa'),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: FilterChip(
                          selected: localProvider == 'JazzCash',
                          label: const Text('JazzCash'),
                          avatar: const Icon(Icons.mobile_friendly, size: 16, color: Colors.red),
                          selectedColor: Colors.red.withValues(alpha: 0.2),
                          onSelected: (_) => setSheetState(() => localProvider = 'JazzCash'),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: FilterChip(
                          selected: localProvider == 'Bank',
                          label: const Text('Bank Transfer'),
                          avatar: const Icon(Icons.account_balance, size: 16, color: Colors.blue),
                          selectedColor: Colors.blue.withValues(alpha: 0.2),
                          onSelected: (_) => setSheetState(() => localProvider = 'Bank'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  // Deposit Instructions Box
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.blue.shade50.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.blue.shade200),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Send PKR 1500.00 to $localProvider:',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: AppColors.textDark),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          localProvider == 'Bank'
                              ? 'Bank Name: Meezan Bank Ltd\nAccount Title: OralVision Healthcare\nIBAN: PK36MEZN0001020304050607'
                              : 'Account Title: OralVision Dental Clinic\n$localProvider Number: 0300-1234567',
                          style: TextStyle(fontSize: 11, color: Colors.blue.shade900),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: senderNumberController,
                    keyboardType: TextInputType.phone,
                    decoration: InputDecoration(
                      labelText: 'Sender Account / Mobile Number',
                      hintText: 'e.g. 0300 9876543',
                      prefixIcon: const Icon(Icons.phone),
                      filled: true,
                      fillColor: const Color(0xFFF8FAFC),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: trxIdController,
                    decoration: InputDecoration(
                      labelText: 'Transaction ID / Reference Number',
                      hintText: 'e.g. TXN987654321',
                      prefixIcon: const Icon(Icons.receipt_long),
                      filled: true,
                      fillColor: const Color(0xFFF8FAFC),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                    ),
                  ),
                ],

                const SizedBox(height: 20),

                // Pay Button
                SizedBox(
                  width: double.infinity,
                  height: 52,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.patient,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      elevation: 2,
                    ),
                    onPressed: processing
                        ? null
                        : () async {
                            String finalMethod = 'Card';
                            String finalTxnId = '';

                            if (paymentCategory == 'card') {
                              if (cardNumberController.text.trim().isEmpty ||
                                  expiryController.text.trim().isEmpty ||
                                  cvvController.text.trim().isEmpty) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Please enter all card details (Card Number, Expiry, CVV).'),
                                    backgroundColor: AppColors.error,
                                  ),
                                );
                                return;
                              }
                              final numStr = cardNumberController.text.trim();
                              finalMethod = numStr.startsWith('5') ? 'Mastercard' : 'Visa Card';
                              finalTxnId = 'TXN-CARD-${DateTime.now().millisecondsSinceEpoch.toString().substring(5)}';
                            } else {
                              if (senderNumberController.text.trim().isEmpty ||
                                  trxIdController.text.trim().isEmpty) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Please enter your Sender Mobile Number and Transaction ID.'),
                                    backgroundColor: AppColors.error,
                                  ),
                                );
                                return;
                              }
                              finalMethod = localProvider;
                              finalTxnId = trxIdController.text.trim().toUpperCase();
                            }

                            setSheetState(() => processing = true);

                            // Brief processing delay for smooth UI feedback
                            await Future.delayed(const Duration(milliseconds: 1200));

                            try {
                              final user = _supabase.auth.currentUser;
                              if (user == null) return;

                              // Insert payment in billing_history
                              final billingRes = await _supabase
                                  .from('billing_history')
                                  .insert({
                                    'patient_id': user.id,
                                    'appointment_id': apt['id'],
                                    'amount': 1500.00,
                                    'status': 'paid',
                                    'payment_method': finalMethod,
                                    'transaction_id': finalTxnId,
                                  })
                                  .select()
                                  .single();

                              // Send in-app notification safely
                              try {
                                await _supabase.from('notifications').insert({
                                  'user_id': user.id,
                                  'title': 'Payment Successful',
                                  'body': 'Paid PKR 1500.00 via $finalMethod for appointment with Dr. $dentistName.',
                                  'type': 'payment',
                                  'is_read': false,
                                });
                              } catch (_) {}

                              if (!mounted) return;
                              Navigator.pop(ctx); // Close checkout sheet

                              _loadAppointments(); // Refresh page list

                              // Generate and share PDF receipt
                              var patientName = 'Patient';
                              try {
                                final pRow = await _supabase
                                    .from('profiles')
                                    .select('full_name')
                                    .eq('id', user.id)
                                    .maybeSingle();
                                patientName = pRow?['full_name'] ?? 'Patient';
                              } catch (_) {}

                              await PdfService.generateReceiptReport(
                                billing: Map<String, dynamic>.from(billingRes),
                                patientName: patientName,
                                dentistName: dentistName,
                                clinicName: clinic,
                                appointmentDate: apt['appointment_date']?.toString() ?? '',
                              );

                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Payment Successful via $finalMethod! PDF Receipt Generated.'),
                                  backgroundColor: Colors.green,
                                ),
                              );
                            } catch (e) {
                              setSheetState(() => processing = false);
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Payment failed: $e'), backgroundColor: AppColors.error),
                              );
                            }
                          },
                    child: processing
                        ? const CircularProgressIndicator(color: Colors.white)
                        : Text(
                            'Pay PKR 1500.00 via ${paymentCategory == 'card' ? 'Card' : localProvider}',
                            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15),
                          ),
                  ),
                ),
                const SizedBox(height: 10),
              ],
            ),
          );
        },
      ),
    );
  }
}
