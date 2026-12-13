import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/colors.dart';
import '../services/pdf_service.dart';
import '../widgets/app_card.dart';

class BillingHistoryScreen extends StatefulWidget {
  const BillingHistoryScreen({super.key});

  @override
  State<BillingHistoryScreen> createState() => _BillingHistoryScreenState();
}

class _BillingHistoryScreenState extends State<BillingHistoryScreen> {
  final _supabase = Supabase.instance.client;
  bool _isLoading = true;
  List<Map<String, dynamic>> _billingHistory = [];

  @override
  void initState() {
    super.initState();
    _loadBillingData();
  }

  Future<void> _loadBillingData() async {
    setState(() => _isLoading = true);
    try {
      final user = _supabase.auth.currentUser;
      if (user == null) return;

      final res = await _supabase
          .from('billing_history')
          .select('*, appointments(*)')
          .eq('patient_id', user.id)
          .order('created_at', ascending: false);

      final list = List<Map<String, dynamic>>.from(res);

      // Backfill dentist profile details
      for (final bill in list) {
        final apt = bill['appointments'];
        if (apt != null && apt['dentist_id'] != null) {
          try {
            final docId = apt['dentist_id'] as String;
            final docProfile = await _supabase.from('profiles').select('full_name').eq('id', docId).maybeSingle();
            final docClinic = await _supabase.from('dentist_profiles').select('clinic_name').eq('user_id', docId).maybeSingle();
            bill['_dentist_name'] = docProfile?['full_name'] ?? 'Dentist';
            bill['_clinic_name'] = docClinic?['clinic_name'] ?? 'Dental Clinic';
          } catch (_) {
            bill['_dentist_name'] = 'Dentist';
            bill['_clinic_name'] = 'Dental Clinic';
          }
        } else {
          bill['_dentist_name'] = 'Dentist';
          bill['_clinic_name'] = 'Dental Clinic';
        }
      }

      setState(() {
        _billingHistory = list;
        _isLoading = false;
      });
    } catch (_) {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _downloadReceipt(Map<String, dynamic> bill) async {
    final user = _supabase.auth.currentUser;
    var patientName = 'Patient';
    if (user != null) {
      try {
        final profile = await _supabase.from('profiles').select('full_name').eq('id', user.id).maybeSingle();
        patientName = profile?['full_name'] ?? 'Patient';
      } catch (_) {}
    }

    final apt = bill['appointments'] ?? {};
    final dentistName = bill['_dentist_name'] ?? 'Dentist';
    final clinicName = bill['_clinic_name'] ?? 'Dental Clinic';
    final aptDate = apt['appointment_date']?.toString() ?? 'N/A';

    await PdfService.generateReceiptReport(
      billing: bill,
      patientName: patientName,
      dentistName: dentistName,
      clinicName: clinicName,
      appointmentDate: aptDate,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.patientBg,
      appBar: AppBar(
        backgroundColor: AppColors.patientDark,
        elevation: 0,
        title: const Text('Payment & Billing History', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator(color: AppColors.patient))
          : _billingHistory.isEmpty
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.receipt_long_outlined, size: 70, color: AppColors.textLight.withOpacity(0.4)),
                      const SizedBox(height: 12),
                      const Text('No transactions or billing logs found.', style: TextStyle(color: AppColors.textLight)),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _loadBillingData,
                  color: AppColors.patient,
                  child: ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: _billingHistory.length,
                    itemBuilder: (ctx, index) {
                      final bill = _billingHistory[index];
                      final amount = bill['amount'] ?? 0;
                      final date = bill['created_at']?.toString().substring(0, 10) ?? '';
                      final status = bill['status'] ?? 'pending';
                      final isPaid = status == 'paid';
                      final dentist = bill['_dentist_name'] ?? 'Dentist';
                      final clinic = bill['_clinic_name'] ?? 'Dental Clinic';

                      return Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        child: AppCard(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'PKR $amount',
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: AppColors.patientDark),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: (isPaid ? Colors.green : Colors.orange).withOpacity(0.15),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Text(
                                      status.toUpperCase(),
                                      style: TextStyle(
                                        color: isPaid ? Colors.green : Colors.orange,
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              const Divider(),
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  const Icon(Icons.local_hospital_outlined, size: 16, color: AppColors.textLight),
                                  const SizedBox(width: 6),
                                  Text('Dr. $dentist  •  $clinic', style: const TextStyle(color: AppColors.textDark, fontSize: 13)),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  const Icon(Icons.calendar_today_outlined, size: 16, color: AppColors.textLight),
                                  const SizedBox(width: 6),
                                  Text('Transaction Date: $date', style: const TextStyle(color: AppColors.textLight, fontSize: 12)),
                                ],
                              ),
                              if (bill['transaction_id'] != null) ...[
                                const SizedBox(height: 4),
                                Row(
                                  children: [
                                    const Icon(Icons.tag, size: 16, color: AppColors.textLight),
                                    const SizedBox(width: 6),
                                    Text('TXN: ${bill['transaction_id']}', style: const TextStyle(color: AppColors.textLight, fontSize: 11)),
                                  ],
                                ),
                              ],
                              if (isPaid) ...[
                                const SizedBox(height: 12),
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    onPressed: () => _downloadReceipt(bill),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: AppColors.patient,
                                      side: const BorderSide(color: AppColors.patient),
                                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                                    ),
                                    icon: const Icon(Icons.download, size: 16),
                                    label: const Text('Download PDF Receipt', style: TextStyle(fontSize: 12)),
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
    );
  }
}
