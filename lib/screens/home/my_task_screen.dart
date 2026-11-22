import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:my_task/core/localization/app_localizations.dart';
import 'package:my_task/data/models/user_model.dart';
import 'package:my_task/data/services/auth_service.dart';

import '../../data/models/task_model.dart';
import '../../data/services/task_service.dart';
import '../../widgets/app_drawer.dart';
import '../../widgets/profile_bottom_sheet.dart';
import '../../widgets/task_card.dart';
import '../create_task/create_task_screen.dart';
import '../notifications/notifications_screen.dart';

class MyTaskScreen extends StatefulWidget {
  const MyTaskScreen({super.key});

  @override
  State<MyTaskScreen> createState() => _MyTaskScreenState();
}

class _MyTaskScreenState extends State<MyTaskScreen> {
  final TaskService _taskService = TaskService();
  final AuthService _authService = AuthService();
  final ImagePicker _imagePicker = ImagePicker();
  final Color primaryBlue = const Color(0xFF5B9BD5);
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  // null = "الكل" | DateTime = تاريخ محدد
  DateTime? selectedDate;
  bool _isUploadingImage = false;
  TaskPriority? _selectedPriorityFilter; // null = كل التصنيفات

  // ============ حالة التحديد المتعدد ============
  bool _isSelectionMode = false;
  final Set<String> _selectedTaskIds = {};

  // ============ الكاش وحالة التحميل ============
  List<TaskModel> _cachedTasks = [];
  StreamSubscription<List<TaskModel>>? _tasksSubscription;

  /// true فقط قبل وصول أول نتيجة من الـ Stream.
  bool _isLoadingTasks = true;

  /// رسالة خطأ الـ Stream إن حصلت (مثل permission-denied).
  String? _tasksError;

  @override
  void initState() {
    super.initState();
    _subscribeToTasks();
  }

  /// 👇 اشتراك موحّد في الـ Stream (يُستخدم في initState وفي السحب للتحديث)
  void _subscribeToTasks() {
    _tasksSubscription?.cancel();
    _tasksSubscription = _taskService.getAllTasksStream().listen(
          (tasks) {
        if (!mounted) return;
        setState(() {
          _cachedTasks = tasks;
          _isLoadingTasks = false;
          _tasksError = null;
        });
      },
      onError: (Object error) {
        if (!mounted) return;
        setState(() {
          _isLoadingTasks = false;
          _tasksError = error.toString();
        });
      },
    );
  }

  /// 👇 السحب للتحديث: يعيد الاشتراك وينتظر أول نتيجة جديدة
  Future<void> _refreshTasks() async {
    if (mounted) {
      setState(() {
        _isLoadingTasks = _cachedTasks.isEmpty; // سبينر فقط إن كانت فارغة
        _tasksError = null;
      });
    }

    final completer = Completer<void>();

    // إلغاء الاشتراك القديم والاشتراك من جديد
    await _tasksSubscription?.cancel();
    _tasksSubscription = _taskService.getAllTasksStream().listen(
          (tasks) {
        if (!mounted) return;
        setState(() {
          _cachedTasks = tasks;
          _isLoadingTasks = false;
          _tasksError = null;
        });
        if (!completer.isCompleted) completer.complete();
      },
      onError: (Object error) {
        if (!mounted) return;
        setState(() {
          _isLoadingTasks = false;
          _tasksError = error.toString();
        });
        if (!completer.isCompleted) completer.complete();
      },
    );

    // مهلة أمان: لا نترك مؤشر السحب معلّقاً أكثر من 8 ثوانٍ
    return completer.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () {
        if (!mounted) return;
        if (!completer.isCompleted) completer.complete();
      },
    );
  }

  @override
  void dispose() {
    _tasksSubscription?.cancel();
    super.dispose();
  }

  // ============================================================
  //                       منطق التحديد
  // ============================================================

  void _toggleSelectionMode() {
    setState(() {
      _isSelectionMode = !_isSelectionMode;
      if (!_isSelectionMode) _selectedTaskIds.clear();
    });
  }

  void _toggleTaskSelection(String taskId) {
    setState(() {
      if (_selectedTaskIds.contains(taskId)) {
        _selectedTaskIds.remove(taskId);
        if (_selectedTaskIds.isEmpty) _isSelectionMode = false;
      } else {
        _selectedTaskIds.add(taskId);
        _isSelectionMode = true;
      }
    });
  }

  void _selectAllTasks() {
    if (_cachedTasks.isEmpty) return;
    setState(() {
      final filtered = _getFilteredTasks();
      if (_selectedTaskIds.length == filtered.length) {
        _selectedTaskIds.clear();
        _isSelectionMode = false;
      } else {
        _selectedTaskIds
          ..clear()
          ..addAll(filtered.map((t) => t.id));
        _isSelectionMode = true;
      }
    });
  }

  List<TaskModel> _getFilteredTasks() {
    List<TaskModel> filteredTasks;
    if (selectedDate == null) {
      filteredTasks = _cachedTasks;
    } else {
      filteredTasks = _cachedTasks.where((task) {
        return task.date.year == selectedDate!.year &&
            task.date.month == selectedDate!.month &&
            task.date.day == selectedDate!.day;
      }).toList();
    }

    if (_selectedPriorityFilter != null) {
      filteredTasks = filteredTasks
          .where((task) => task.priority == _selectedPriorityFilter)
          .toList();
    }
    return filteredTasks;
  }

  Future<void> _deleteSelectedTasks() async {
    if (_selectedTaskIds.isEmpty) return;
    final l10n = AppLocalizations.of(context)!;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.deleteTask),
        content: Text(l10n.deleteTasksConfirm(_selectedTaskIds.length)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.cancel)),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l10n.delete,
                  style: const TextStyle(color: Colors.red))),
        ],
      ),
    );

    if (confirm == true) {
      for (final id in _selectedTaskIds) {
        await _taskService.deleteTask(id);
      }
      if (!mounted) return;
      setState(() {
        _selectedTaskIds.clear();
        _isSelectionMode = false;
      });
    }
  }

  // ============================================================
  //                       الملف الشخصي
  // ============================================================

  Future<void> _showProfile() async {
    final user = await _authService.getCurrentUserData();
    if (user == null || !mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
      ),
      builder: (_) => ProfileBottomSheet(user: user),
    );
  }

  Future<void> _showImagePickerOptions() async {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final textColor = theme.colorScheme.onSurface;
    final sheetColor = theme.colorScheme.surface;

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
      ),
      builder: (ctx) => Container(
        decoration: BoxDecoration(
          color: sheetColor,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(30),
            topRight: Radius.circular(30),
          ),
        ),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 12),
                width: 45,
                height: 5,
                decoration: BoxDecoration(
                  color: textColor.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                l10n.changeProfilePicture,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: textColor,
                ),
              ),
              const SizedBox(height: 20),
              _pickerOption(
                icon: Icons.camera_alt_rounded,
                label: l10n.takePhoto,
                color: primaryBlue,
                textColor: textColor,
                onTap: () async {
                  Navigator.pop(ctx);
                  await _pickAndUploadImage(ImageSource.camera);
                },
              ),
              _pickerOption(
                icon: Icons.photo_library_rounded,
                label: l10n.chooseFromGallery,
                color: primaryBlue,
                textColor: textColor,
                onTap: () async {
                  Navigator.pop(ctx);
                  await _pickAndUploadImage(ImageSource.gallery);
                },
              ),
              _pickerOption(
                icon: Icons.delete_outline_rounded,
                label: l10n.removePhoto,
                color: Colors.red.shade400,
                textColor: textColor,
                onTap: () async {
                  Navigator.pop(ctx);
                  await _removeProfileImage();
                },
              ),
              const SizedBox(height: 20),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pickerOption({
    required IconData icon,
    required String label,
    required Color color,
    required Color textColor,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withOpacity(0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: textColor,
                ),
              ),
            ),
            Icon(
              Icons.arrow_forward_ios_rounded,
              size: 14,
              color: textColor.withOpacity(0.3),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickAndUploadImage(ImageSource source) async {
    final l10n = AppLocalizations.of(context)!;

    try {
      final XFile? pickedFile = await _imagePicker.pickImage(
        source: source,
        imageQuality: 75,
        maxWidth: 800,
        maxHeight: 800,
      );

      if (pickedFile == null) return;

      if (!mounted) return;
      setState(() => _isUploadingImage = true);

      final File imageFile = File(pickedFile.path);
      await _authService.uploadProfileImage(imageFile);

      if (!mounted) return;
      setState(() => _isUploadingImage = false);

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(l10n.profileUpdated),
          backgroundColor: Colors.green.shade600,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isUploadingImage = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('${l10n.imageUploadFailed}: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Future<void> _removeProfileImage() async {
    final l10n = AppLocalizations.of(context)!;

    try {
      setState(() => _isUploadingImage = true);
      await _authService.removeProfileImage();
      if (!mounted) return;
      setState(() => _isUploadingImage = false);

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(l10n.photoRemoved),
          backgroundColor: Colors.orange.shade600,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isUploadingImage = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  // ============================================================
  //                          BUILD
  // ============================================================

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isArabic = Localizations.localeOf(context).languageCode == 'ar';
    final bgColor = theme.scaffoldBackgroundColor;

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: bgColor,
      drawer: const AppDrawer(),
      body: Stack(
        children: [
          Container(
            height: 350,
            decoration: BoxDecoration(
              color: primaryBlue,
              borderRadius: const BorderRadius.only(
                bottomLeft: Radius.circular(35),
                bottomRight: Radius.circular(35),
              ),
            ),
          ),
          SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildHeader(l10n),
                const SizedBox(height: 25),
                _buildTitleRow(l10n),
                const SizedBox(height: 25),
                Expanded(
                  child: _buildTasksArea(
                    isDark: isDark,
                    isArabic: isArabic,
                    l10n: l10n,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------- الهيدر ----------
  Widget _buildHeader(AppLocalizations l10n) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
      child: Row(
        children: [
          if (_isSelectionMode) ...[
            _squareIconButton(
              icon: Icons.close_rounded,
              onTap: _toggleSelectionMode,
            ),
            const SizedBox(width: 12),
            Container(
              padding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.2),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                l10n.selectedCount(_selectedTaskIds.length),
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                ),
              ),
            ),
            const Spacer(),
            _squareIconButton(
              icon: Icons.select_all_rounded,
              onTap: _selectAllTasks,
            ),
            const SizedBox(width: 8),
            _squareIconButton(
              icon: Icons.delete_rounded,
              onTap: _deleteSelectedTasks,
            ),
          ] else ...[
            _squareIconButton(
              icon: Icons.menu_rounded,
              onTap: () => _scaffoldKey.currentState?.openDrawer(),
            ),
            const SizedBox(width: 12),
            _squareIconButton(
              icon: Icons.notifications_none_rounded,
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const NotificationsScreen(),
                  ),
                );
              },
            ),
            const SizedBox(width: 12),
            _squareIconButton(
              icon: Icons.checklist_rounded,
              onTap: () {
                setState(() {
                  _isSelectionMode = true;
                  _selectedTaskIds.clear();
                });
              },
            ),
            const Spacer(),
            _buildAvatar(),
          ],
        ],
      ),
    );
  }

  Widget _buildAvatar() {
    return StreamBuilder<UserModel?>(
      stream: _authService.getCurrentUserStream(),
      builder: (context, snapshot) {
        final user = snapshot.data;
        final photoUrl = user?.photoUrl;

        return GestureDetector(
          onTap: _showProfile,
          onLongPress: _showImagePickerOptions,
          child: Stack(
            children: [
              Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.white.withOpacity(0.6),
                    width: 2,
                  ),
                ),
                child: CircleAvatar(
                  radius: 22,
                  backgroundColor: Colors.white.withOpacity(0.2),
                  backgroundImage:
                  photoUrl != null && photoUrl.isNotEmpty
                      ? NetworkImage(photoUrl)
                      : null,
                  child: photoUrl == null || photoUrl.isEmpty
                      ? const Icon(
                    Icons.person_rounded,
                    color: Colors.white,
                    size: 24,
                  )
                      : null,
                ),
              ),
              if (_isUploadingImage)
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.5),
                      shape: BoxShape.circle,
                    ),
                    child: const Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTitleRow(AppLocalizations l10n) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.appName,
                style: const TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.bold,
                  color: Colors.white,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                l10n.today,
                style: TextStyle(
                  fontSize: 15,
                  color: Colors.white.withOpacity(0.85),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          const Spacer(),
          GestureDetector(
            onTap: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const CreateTaskScreen()),
              );
            },
            child: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(0.25),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(
                Icons.add_rounded,
                color: Colors.white,
                size: 30,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------- منطقة المهام ----------
  Widget _buildTasksArea({
    required bool isDark,
    required bool isArabic,
    required AppLocalizations l10n,
  }) {
    // 1) تحميل أولي
    if (_isLoadingTasks) {
      return Column(
        children: [
          _buildDateBar(
            context: context,
            dates: const [],
            isDark: isDark,
            isArabic: isArabic,
            l10n: l10n,
          ),
          const Expanded(
            child: Center(
              child: CircularProgressIndicator(color: Color(0xFF5B9BD5)),
            ),
          ),
        ],
      );
    }

    // 2) خطأ
    if (_tasksError != null) {
      return Column(
        children: [
          _buildDateBar(
            context: context,
            dates: const [],
            isDark: isDark,
            isArabic: isArabic,
            l10n: l10n,
          ),
          Expanded(
            child: RefreshIndicator(
              color: primaryBlue,
              onRefresh: _refreshTasks,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  SizedBox(
                    height:
                    MediaQuery.of(context).size.height * 0.5,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.error_outline_rounded,
                                size: 55, color: Colors.red.shade400),
                            const SizedBox(height: 12),
                            Text(
                              l10n.tasksLoadFailed,
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                                color: isDark
                                    ? Colors.white
                                    : Colors.black87,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _tasksError!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: isDark
                                    ? Colors.white54
                                    : Colors.grey.shade600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    // 3) لا توجد مهام مطلقاً
    if (_cachedTasks.isEmpty) {
      return Column(
        children: [
          _buildDateBar(
            context: context,
            dates: const [],
            isDark: isDark,
            isArabic: isArabic,
            l10n: l10n,
          ),
          Expanded(
            child: RefreshIndicator(
              color: primaryBlue,
              onRefresh: _refreshTasks,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  SizedBox(
                    height:
                    MediaQuery.of(context).size.height * 0.5,
                    child: _emptyState(l10n, isDark),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    // 4) قائمة المهام
    return _buildDateBarAndTasks(
      context: context,
      allTasks: _cachedTasks,
      isDark: isDark,
      isArabic: isArabic,
      l10n: l10n,
    );
  }

  // ============ شريط التواريخ + قائمة المهام ============
  Widget _buildDateBarAndTasks({
    required BuildContext context,
    required List<TaskModel> allTasks,
    required bool isDark,
    required bool isArabic,
    required AppLocalizations l10n,
  }) {
    final Set<String> uniqueDatesSet = {};
    final List<DateTime> uniqueDates = [];

    for (final task in allTasks) {
      final d = DateTime(task.date.year, task.date.month, task.date.day);
      final key = '${d.year}-${d.month}-${d.day}';
      if (!uniqueDatesSet.contains(key)) {
        uniqueDatesSet.add(key);
        uniqueDates.add(d);
      }
    }

    uniqueDates.sort((a, b) => a.compareTo(b));

    List<TaskModel> filteredTasks;
    if (selectedDate == null) {
      filteredTasks = allTasks;
    } else {
      filteredTasks = allTasks.where((task) {
        return task.date.year == selectedDate!.year &&
            task.date.month == selectedDate!.month &&
            task.date.day == selectedDate!.day;
      }).toList();
    }

    if (_selectedPriorityFilter != null) {
      filteredTasks = filteredTasks
          .where((task) => task.priority == _selectedPriorityFilter)
          .toList();
    }

    return Column(
      children: [
        _buildDateBar(
          context: context,
          dates: uniqueDates,
          isDark: isDark,
          isArabic: isArabic,
          l10n: l10n,
        ),
        const SizedBox(height: 20),
        _buildPriorityFilterBar(
          isDark: isDark,
          isArabic: isArabic,
          l10n: l10n,
        ),
        const SizedBox(height: 20),
        Expanded(
          child: filteredTasks.isEmpty
              ? RefreshIndicator(
            color: primaryBlue,
            onRefresh: _refreshTasks,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                SizedBox(
                  height:
                  MediaQuery.of(context).size.height * 0.45,
                  child: _emptyState(l10n, isDark),
                ),
              ],
            ),
          )
              : RefreshIndicator(
            color: primaryBlue,
            onRefresh: _refreshTasks,
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(
                horizontal: 20,
                vertical: 5,
              ),
              itemCount: filteredTasks.length,
              itemBuilder: (context, index) {
                final task = filteredTasks[index];
                return TaskCard(
                  task: task,
                  primaryBlue: primaryBlue,
                  isSelectionMode: _isSelectionMode,
                  isSelected: _selectedTaskIds.contains(task.id),
                  onSelectToggle: () =>
                      _toggleTaskSelection(task.id),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  // ============ شريط التواريخ ============
  Widget _buildDateBar({
    required BuildContext context,
    required List<DateTime> dates,
    required bool isDark,
    required bool isArabic,
    required AppLocalizations l10n,
  }) {
    return SizedBox(
      height: 70,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsetsDirectional.only(start: 20, end: 10),
        children: [
          _buildDateChip(
            label: isArabic ? 'الكل' : 'All',
            subLabel: '📋',
            isSelected: selectedDate == null,
            onTap: () => setState(() => selectedDate = null),
          ),
          ...dates.map((date) {
            final isSelected = selectedDate != null &&
                selectedDate!.year == date.year &&
                selectedDate!.month == date.month &&
                selectedDate!.day == date.day;

            return _buildDateChip(
              label: date.day.toString().padLeft(2, '0'),
              subLabel: _getWeekdayShort(date, isArabic),
              isSelected: isSelected,
              onTap: () => setState(() => selectedDate = date),
            );
          }).toList(),
        ],
      ),
    );
  }

  Widget _buildDateChip({
    required String label,
    required String subLabel,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minWidth: 55),
        margin: const EdgeInsetsDirectional.only(end: 12),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: isSelected ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isSelected ? Colors.white : Colors.white.withOpacity(0.4),
            width: 1.5,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: isSelected ? primaryBlue : Colors.white,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              subLabel,
              style: TextStyle(
                fontSize: 12,
                color: isSelected
                    ? primaryBlue.withOpacity(0.6)
                    : Colors.white70,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _getWeekdayShort(DateTime date, bool isArabic) {
    if (isArabic) {
      const days = ['إث', 'ثل', 'أر', 'خم', 'جم', 'سب', 'أح'];
      return days[date.weekday - 1];
    } else {
      const days = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
      return days[date.weekday - 1];
    }
  }

  // ============ Empty State ============
  Widget _emptyState(AppLocalizations l10n, bool isDark) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 110,
            height: 110,
            decoration: BoxDecoration(
              color: primaryBlue.withOpacity(0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.task_alt_rounded,
              size: 55,
              color: primaryBlue.withOpacity(0.6),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            l10n.noTasks,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: isDark ? Colors.white : Colors.black87,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            l10n.noTasksSubtitle,
            style: TextStyle(
              fontSize: 13,
              color: isDark ? Colors.white54 : Colors.grey.shade600,
            ),
          ),
        ],
      ),
    );
  }

  // ============ زر مربع أعلى الشاشة ============
  Widget _squareIconButton({
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.2),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: Colors.white, size: 20),
      ),
    );
  }

  // ============ شريط فلترة الأولوية ============
  Widget _buildPriorityFilterBar({
    required bool isDark,
    required bool isArabic,
    required AppLocalizations l10n,
  }) {
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        children: [
          _buildPriorityFilterChip(
            priority: null,
            label: l10n.all,
            icon: Icons.list_alt_rounded,
            color: isDark ? Colors.white : Colors.cyan,
            isDark: isDark,
          ),
          const SizedBox(width: 8),
          _buildPriorityFilterChip(
            priority: TaskPriority.notImportant,
            label: l10n.priorityNotImportant,
            icon: Icons.low_priority_rounded,
            color: const Color(0xFF9E9E9E),
            isDark: isDark,
          ),
          const SizedBox(width: 8),
          _buildPriorityFilterChip(
            priority: TaskPriority.normal,
            label: l10n.priorityNormal,
            icon: Icons.flag_outlined,
            color: const Color(0xFF2E5C8A),
            isDark: isDark,
          ),
          const SizedBox(width: 8),
          _buildPriorityFilterChip(
            priority: TaskPriority.important,
            label: l10n.priorityImportant,
            icon: Icons.flag_rounded,
            color: const Color(0xFFFF9800),
            isDark: isDark,
          ),
          const SizedBox(width: 8),
          _buildPriorityFilterChip(
            priority: TaskPriority.veryImportant,
            label: l10n.priorityVeryImportant,
            icon: Icons.priority_high_rounded,
            color: const Color(0xFFF44336),
            isDark: isDark,
          ),
        ],
      ),
    );
  }

  Widget _buildPriorityFilterChip({
    required TaskPriority? priority,
    required String label,
    required IconData icon,
    required Color color,
    required bool isDark,
  }) {
    final isSelected = _selectedPriorityFilter == priority;
    final textColor = isDark ? Colors.white : const Color(0xFF1A1A1A);
    final cardColor = isDark ? const Color(0xFF1E1E1E) : Colors.white;

    return GestureDetector(
      onTap: () => setState(() => _selectedPriorityFilter = priority),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? color.withOpacity(0.15) : cardColor,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isSelected ? color : color.withOpacity(0.3),
            width: isSelected ? 2 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 14),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                color: isSelected ? color : textColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}