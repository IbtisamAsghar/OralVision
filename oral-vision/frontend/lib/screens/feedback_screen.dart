import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/colors.dart';
import '../widgets/app_card.dart';

class FeedbackScreen extends StatefulWidget {
  const FeedbackScreen({super.key});

  @override
  State<FeedbackScreen> createState() => _FeedbackScreenState();
}

class _FeedbackScreenState extends State<FeedbackScreen> {
  final _supabase = Supabase.instance.client;
  final _commentsController = TextEditingController();
  
  String _category = 'general'; // 'general', 'bug', 'suggestion'
  int _rating = 5;
  bool _isSubmitting = false;
  String? _myRole;
  bool _isLoadingRole = true;

  @override
  void initState() {
    super.initState();
    _loadUserRole();
  }

  @override
  void dispose() {
    _commentsController.dispose();
    super.dispose();
  }

  Future<void> _loadUserRole() async {
    final uid = _supabase.auth.currentUser?.id;
    if (uid == null) {
      setState(() => _isLoadingRole = false);
      return;
    }
    try {
      final res = await _supabase.from('profiles').select('role').eq('id', uid).maybeSingle();
      if (res != null) {
        setState(() {
          _myRole = res['role']?.toString();
        });
      }
    } catch (_) {}
    setState(() => _isLoadingRole = false);
  }

  Future<void> _submitFeedback() async {
    if (_commentsController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please add some comments before submitting.'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      final user = _supabase.auth.currentUser;
      
      await _supabase.from('user_feedback').insert({
        'user_id': user?.id,
        'rating': _rating,
        'comments': _commentsController.text.trim(),
        'category': _category,
      });

      if (!mounted) return;
      
      // Show success dialog
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: (_myRole == 'dentist' ? AppColors.dentist : AppColors.patient).withOpacity(0.12),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.check_circle,
                  color: _myRole == 'dentist' ? AppColors.dentist : AppColors.patient,
                  size: 48,
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Thank You!',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              const Text(
                'Your feedback helps us make OralVision better. We appreciate your response.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textLight, fontSize: 13),
              ),
            ],
          ),
          actions: [
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _myRole == 'dentist' ? AppColors.dentist : AppColors.patient,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: () {
                  Navigator.pop(ctx); // Close dialog
                  Navigator.pop(context); // Go back
                },
                child: const Text('Back to Profile', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              ),
            ),
          ],
        ),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to submit feedback: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDentist = _myRole == 'dentist';
    final activeThemeColor = isDentist ? AppColors.dentist : AppColors.patient;
    final activeDarkColor = isDentist ? AppColors.dentistDark : AppColors.patientDark;
    final activeBgColor = isDentist ? AppColors.dentistBg : AppColors.patientBg;

    if (_isLoadingRole) {
      return Scaffold(
        backgroundColor: AppColors.patientBg,
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      backgroundColor: activeBgColor,
      appBar: AppBar(
        backgroundColor: activeDarkColor,
        title: const Text('App Feedback & Survey', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Hero card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: isDentist
                      ? [AppColors.dentistDark, AppColors.dentistAccent]
                      : [AppColors.patientDark, AppColors.patientAccent],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: activeThemeColor.withOpacity(0.3),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'We Value Your Opinion!',
                    style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  SizedBox(height: 6),
                  Text(
                    'Tell us about your experience using OralVision. Report bugs, suggest features, or rate the app.',
                    style: TextStyle(color: Colors.white70, fontSize: 12, height: 1.4),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),

            // Main feedback card
            AppCard(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Category selection
                  const Text('Select Category', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      _categoryChip('general', 'General', Icons.feedback),
                      const SizedBox(width: 8),
                      _categoryChip('bug', 'Bug Report', Icons.bug_report),
                      const SizedBox(width: 8),
                      _categoryChip('suggestion', 'Suggestion', Icons.lightbulb),
                    ],
                  ),
                  const SizedBox(height: 20),

                  // Rating selection
                  const Text('Rate Your Experience', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(5, (index) {
                      final starVal = index + 1;
                      return IconButton(
                        icon: Icon(
                          _rating >= starVal ? Icons.star : Icons.star_border,
                          size: 38,
                          color: Colors.amber,
                        ),
                        onPressed: () {
                          setState(() => _rating = starVal);
                        },
                      );
                    }),
                  ),
                  Center(
                    child: Text(
                      _ratingText(_rating),
                      style: TextStyle(
                        color: activeThemeColor,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),

                  // Comments text field
                  const Text('Comments & Details', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _commentsController,
                    maxLines: 5,
                    decoration: InputDecoration(
                      hintText: _category == 'bug'
                          ? 'What went wrong? Please describe the issue/steps to reproduce...'
                          : _category == 'suggestion'
                              ? 'What new features would you like to see? How can we improve?'
                              : 'Tell us what you like or dislike about OralVision...',
                      hintStyle: const TextStyle(fontSize: 12, color: AppColors.textLight),
                      filled: true,
                      fillColor: const Color(0xFFF8F9FA),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: activeThemeColor.withOpacity(0.15)),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: activeThemeColor, width: 1.5),
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),

                  // Submit button
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: activeThemeColor,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 2,
                      ),
                      onPressed: _isSubmitting ? null : _submitFeedback,
                      child: _isSubmitting
                          ? const CircularProgressIndicator(color: Colors.white)
                          : const Text(
                              'Submit Feedback',
                              style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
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

  Widget _categoryChip(String val, String label, IconData icon) {
    final isSelected = _category == val;
    final isDentist = _myRole == 'dentist';
    final activeThemeColor = isDentist ? AppColors.dentist : AppColors.patient;

    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _category = val),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: isSelected ? activeThemeColor : Colors.grey.shade100,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isSelected ? activeThemeColor : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: Column(
            children: [
              Icon(
                icon,
                color: isSelected ? Colors.white : AppColors.textLight,
                size: 18,
              ),
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(
                  color: isSelected ? Colors.white : AppColors.textLight,
                  fontSize: 10,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _ratingText(int rating) {
    switch (rating) {
      case 1:
        return 'Terrible 😞';
      case 2:
        return 'Poor 🙁';
      case 3:
        return 'Average 😐';
      case 4:
        return 'Good 🙂';
      case 5:
      default:
        return 'Excellent! 😄';
    }
  }
}
