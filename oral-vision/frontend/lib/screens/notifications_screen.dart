import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../utils/colors.dart';
import '../widgets/app_card.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  final _supabase = Supabase.instance.client;
  bool _isLoading = true;
  List<Map<String, dynamic>> _notifications = [];
  String? _myRole;

  @override
  void initState() {
    super.initState();
    _determineRole().then((_) {
      _loadNotifications();
    });
  }

  Future<void> _determineRole() async {
    final uid = _supabase.auth.currentUser?.id;
    if (uid == null) return;
    try {
      final res = await _supabase.from('profiles').select('role').eq('id', uid).maybeSingle();
      if (res != null) {
        setState(() {
          _myRole = res['role']?.toString();
        });
      }
    } catch (_) {}
  }

  Future<void> _loadNotifications() async {
    setState(() => _isLoading = true);
    try {
      final user = _supabase.auth.currentUser;
      if (user == null) return;

      final res = await _supabase
          .from('notifications')
          .select()
          .eq('user_id', user.id)
          .order('created_at', ascending: false);

      setState(() {
        _notifications = List<Map<String, dynamic>>.from(res);
        _isLoading = false;
      });
    } catch (_) {
      setState(() => _isLoading = false);
    }
  }

  Future<void> _markAllAsRead() async {
    final user = _supabase.auth.currentUser;
    if (user == null) return;

    try {
      await _supabase
          .from('notifications')
          .update({'is_read': true})
          .eq('user_id', user.id);
      
      _loadNotifications();
    } catch (_) {}
  }

  Future<void> _deleteNotification(String id) async {
    try {
      await _supabase.from('notifications').delete().eq('id', id);
      _loadNotifications();
    } catch (_) {}
  }

  IconData _iconForType(String type) {
    switch (type.toLowerCase()) {
      case 'appointment':
        return Icons.calendar_month;
      case 'report':
        return Icons.analytics;
      case 'payment':
        return Icons.payment;
      case 'message':
        return Icons.message_outlined;
      case 'reminder':
      default:
        return Icons.notifications;
    }
  }

  Color _colorForType(String type, Color primaryThemeColor) {
    switch (type.toLowerCase()) {
      case 'appointment':
        return Colors.blue;
      case 'report':
        return Colors.teal;
      case 'payment':
        return Colors.green;
      case 'message':
        return Colors.purple;
      case 'reminder':
      default:
        return primaryThemeColor;
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeThemeColor = _myRole == 'dentist' ? AppColors.dentist : AppColors.patient;
    final activeBgColor = _myRole == 'dentist' ? AppColors.dentistBg : AppColors.patientBg;

    return Scaffold(
      backgroundColor: activeBgColor,
      appBar: AppBar(
        backgroundColor: _myRole == 'dentist' ? AppColors.dentistDark : AppColors.patientDark,
        elevation: 0,
        title: const Text('Notifications', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          if (_notifications.any((n) => n['is_read'] == false))
            TextButton(
              onPressed: _markAllAsRead,
              child: const Text('Mark all read', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
            ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _notifications.isEmpty
              ? Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.notifications_none_outlined, size: 70, color: AppColors.textLight.withOpacity(0.4)),
                      const SizedBox(height: 12),
                      const Text('Your notification tray is empty.', style: TextStyle(color: AppColors.textLight)),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _loadNotifications,
                  color: activeThemeColor,
                  child: ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: _notifications.length,
                    itemBuilder: (ctx, index) {
                      final notif = _notifications[index];
                      final id = notif['id'].toString();
                      final title = notif['title'] ?? 'Alert';
                      final body = notif['body'] ?? '';
                      final type = notif['type'] ?? 'reminder';
                      final isRead = notif['is_read'] == true;
                      final date = notif['created_at']?.toString().substring(0, 10) ?? '';

                      return Dismissible(
                        key: Key(id),
                        direction: DismissDirection.endToStart,
                        background: Container(
                          padding: const EdgeInsets.only(right: 20),
                          alignment: Alignment.centerRight,
                          color: AppColors.error,
                          child: const Icon(Icons.delete, color: Colors.white),
                        ),
                        onDismissed: (_) => _deleteNotification(id),
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          child: AppCard(
                            padding: const EdgeInsets.all(16),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                CircleAvatar(
                                  backgroundColor: _colorForType(type, activeThemeColor).withOpacity(0.15),
                                  child: Icon(_iconForType(type), color: _colorForType(type, activeThemeColor)),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Expanded(
                                            child: Text(
                                              title,
                                              style: TextStyle(
                                                fontWeight: isRead ? FontWeight.w600 : FontWeight.bold,
                                                color: isRead ? AppColors.textDark : activeThemeColor,
                                                fontSize: 14,
                                              ),
                                            ),
                                          ),
                                          Text(date, style: const TextStyle(fontSize: 10, color: AppColors.textLight)),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        body,
                                        style: TextStyle(
                                          color: isRead ? AppColors.textLight : AppColors.textDark,
                                          fontSize: 13,
                                          height: 1.35,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
    );
  }
}
