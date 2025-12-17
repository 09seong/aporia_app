// lib/main.dart
// Aporia - 당뇨 관리 앱 (최종 통합본: Real Server + LogMeal + DataStore)

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io'; // Platform 확인용
import 'dart:ui' as ui; // TextDirection 충돌 방지

import 'package:flutter/foundation.dart'; // kIsWeb 확인용
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:image_picker/image_picker.dart';
import 'package:http/http.dart' as http;
import 'package:fl_chart/fl_chart.dart';

/// 앱 전체 포인트 컬러
const Color pointColor = Color(0xFFF7D000);

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final hasUser = prefs.containsKey(UserProvider.prefsKey);
  
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => UserProvider()..initFromPrefs()),
        ChangeNotifierProvider(create: (_) => DataStore()), 
        ChangeNotifierProvider(create: (_) => SettingsModel()), 
      ],
      child: MyApp(startWithOnboarding: !hasUser),
    ),
  );
}

class MyApp extends StatelessWidget {
  final bool startWithOnboarding;
  const MyApp({super.key, required this.startWithOnboarding});

  @override
  Widget build(BuildContext context) {
    final baseTextTheme = GoogleFonts.notoSansKrTextTheme(
      ThemeData.dark().textTheme,
    );
    
    return MaterialApp(
      title: 'Aporia',
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF121212),
        primaryColor: const Color(0xFFF7D000),
        cardColor: const Color(0xFF1E1E1E),
        textTheme: baseTextTheme,
        colorScheme: ThemeData.dark().colorScheme.copyWith(secondary: const Color(0xFFF7D000)),
      ),
      home: startWithOnboarding ? const OnboardingScreen() : const MainScreen(),
      debugShowCheckedModeBanner: false,
    );
  }
}

/// UserProvider: 사용자 프로필 관리
class UserProvider extends ChangeNotifier {
  static const String prefsKey = 'aporia_user_v1';
  String? gender; 
  int? age;
  int? heightCm;
  double? weightKg;
  String diabetesType = '2형';

  bool get isComplete => gender != null && age != null && heightCm != null && weightKg != null;

  double get bmi {
    if (heightCm == null || weightKg == null || heightCm == 0) return 0.0;
    final h = heightCm! / 100.0;
    return weightKg! / (h * h);
  }

  Future<void> initFromPrefs() async {
    final sp = await SharedPreferences.getInstance();
    if (!sp.containsKey(prefsKey)) return;
    try {
      final raw = sp.getString(prefsKey);
      if (raw == null) return;
      final m = json.decode(raw) as Map<String, dynamic>;
      gender = m['gender'];
      age = (m['age'] as num?)?.toInt();
      heightCm = (m['heightCm'] as num?)?.toInt();
      weightKg = (m['weightKg'] as num?)?.toDouble();
      diabetesType = m['diabetesType'] ?? diabetesType;
      notifyListeners();
    } catch (_) {}
  }

  Future<void> saveToPrefs() async {
    final sp = await SharedPreferences.getInstance();
    final m = {
      'gender': gender,
      'age': age,
      'heightCm': heightCm,
      'weightKg': weightKg,
      'diabetesType': diabetesType,
    };
    await sp.setString(prefsKey, json.encode(m));
    notifyListeners();
  }

  void setProfile({String? g, int? a, int? h, double? w, String? dtype}) {
    if (g != null) gender = g;
    if (a != null) age = a;
    if (h != null) heightCm = h;
    if (w != null) weightKg = w;
    if (dtype != null) diabetesType = dtype;
    notifyListeners();
  }

  // 서버 전송용 가짜 과거 데이터 생성 (실제 데이터가 부족할 때 사용)
  List<double> generateGlucoseHistory({int len = 60}) {
    final rnd = Random(42);
    List<double> base = List.generate(24, (i) => 90 + rnd.nextInt(80).toDouble());
    final out = <double>[];
    while (out.length < len) {
      out.addAll(base);
    }
    return out.sublist(out.length - len);
  }
}

/// DataStore: 날짜별 혈당 기록 저장 (과거 기록 포함)
// [수정] 진짜 당뇨 환자처럼 식후 혈당이 팍팍 튀는 데이터 생성기
class DataStore extends ChangeNotifier {
  Map<String, List<Map<String, dynamic>>> _store = {};
  static const String _prefsKey = 'cgm_datastore_v1';

  DataStore() { _loadFromPrefs(); }

  Future<void> _loadFromPrefs() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_prefsKey);
    if (raw != null) {
      try {
        final Map<String, dynamic> decoded = json.decode(raw);
        _store = decoded.map((k, v) => MapEntry(k, List<Map<String, dynamic>>.from(v)));
        notifyListeners();
      } catch (_) {}
    }
  }

  Future<void> _saveToPrefs() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_prefsKey, json.encode(_store));
  }

  List<Map<String, dynamic>> getEntriesForDate(DateTime date) {
    final key = DateFormat('yyyy-MM-dd').format(date);
    return List<Map<String, dynamic>>.from(_store[key] ?? []);
  }

  Future<void> addEntry(DateTime date, String time, double value) async {
    final key = DateFormat('yyyy-MM-dd').format(date);
    final list = _store.putIfAbsent(key, () => []);
    list.add({'time': time, 'value': value});
    list.sort((a, b) => (a['time'] as String).compareTo(b['time'] as String));
    await _saveToPrefs();
    notifyListeners();
  }

  Future<void> removeEntry(DateTime date, int index) async {
    final key = DateFormat('yyyy-MM-dd').format(date);
    final list = _store[key];
    if (list != null && index >= 0 && index < list.length) {
      list.removeAt(index);
      await _saveToPrefs();
      notifyListeners();
    }
  }

  // ★★★ [핵심] 당뇨 환자 리얼 시뮬레이션 (식사 시간 스파이크 적용) ★★★
  Future<void> generateTestData() async {
    final today = DateTime.now();
    final key = DateFormat('yyyy-MM-dd').format(today);
    
    _store[key] = []; // 초기화

    // 0시부터 24시까지 5분 간격 (총 288개 포인트)
    // 8시, 13시, 19시에 식사했다고 가정하고 혈당을 폭발시킵니다.
    for (int i = 0; i < 288; i++) {
      int hour = (i * 5) ~/ 60; // 0 ~ 23시
      int minute = (i * 5) % 60;
      
      // 1. 기본 공복 혈당 (당뇨 환자니까 높게 잡음: 110 ~ 130)
      double glucose = 120.0 + (Random().nextDouble() * 10 - 5); 

      // 2. 식사 스파이크 (Meal Spikes)
      // 아침(8시~11시), 점심(13시~16시), 저녁(19시~22시)에 혈당 상승
      double spike = 0.0;
      
      // 아침 (8시 시작)
      if (hour >= 8 && hour < 11) {
        // 식후 1시간 뒤 피크, 그 후 천천히 하강
        double progress = ((hour - 8) * 60 + minute) / 180.0; // 0.0 ~ 1.0
        if (progress < 0.3) spike = progress * 200; // 급상승
        else spike = (1.0 - progress) * 80; // 서서히 하강
      }
      // 점심 (13시 시작)
      else if (hour >= 13 && hour < 16) {
        double progress = ((hour - 13) * 60 + minute) / 180.0;
        if (progress < 0.3) spike = progress * 250; // 점심은 더 많이 먹어서 급상승
        else spike = (1.0 - progress) * 100;
      }
      // 저녁 (19시 시작)
      else if (hour >= 19 && hour < 22) {
        double progress = ((hour - 19) * 60 + minute) / 180.0;
        if (progress < 0.3) spike = progress * 220; 
        else spike = (1.0 - progress) * 90;
      }

      glucose += spike;

      // 3. 랜덤 노이즈 추가 (너무 매끄러우면 가짜 같으니까)
      glucose += (Random().nextDouble() * 10 - 5);

      // 4. 현실적인 범위 제한 (저혈당 60, 고혈당 400)
      if (glucose < 70) glucose = 75.0;
      if (glucose > 350) glucose = 340.0;

      // 시간 문자열 생성
      String hStr = hour.toString().padLeft(2, '0');
      String mStr = minute.toString().padLeft(2, '0');
      
      _store[key]!.add({'time': "$hStr:$mStr", 'value': glucose});
    }
    
    await _saveToPrefs();
    notifyListeners();
  }

  // 예측용 데이터 추출
  List<double> getRecentValues({int len = 60}) {
    final key = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final list = _store[key] ?? [];
    List<double> values = list.map((e) => (e['value'] as num).toDouble()).toList();
    
    // 모자르면 120(당뇨 기본값)으로 채움
    if (values.length < len) {
       while (values.length < len) values.insert(0, 120.0);
    } else {
       // 데이터가 많으면 '현재 시간'에 해당하는 데이터만 가져오거나 끝부분만 자름
       // 여기선 간단하게 시뮬레이션된 하루 데이터의 '지금 시간' 쯤을 가져오도록 수정
       int nowIdx = (DateTime.now().hour * 60 + DateTime.now().minute) ~/ 5;
       if (nowIdx < len) nowIdx = len; 
       if (nowIdx > values.length) nowIdx = values.length;
       
       values = values.sublist(nowIdx - len, nowIdx);
    }
    return values;
  }
}

/// OnboardingScreen: 초기 설정
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});
  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _formKey = GlobalKey<FormState>();
  final _heightCtrl = TextEditingController();
  final _weightCtrl = TextEditingController();
  final _ageCtrl = TextEditingController();
  String _gender = 'M';
  String _diabetes = '2형';

  @override
  void initState() {
    super.initState();
    _ageCtrl.text = '30';
    _heightCtrl.text = '170';
    _weightCtrl.text = '70';
  }

  void _onStart() async {
    if (!_formKey.currentState!.validate()) return;
    final provider = Provider.of<UserProvider>(context, listen: false);
    final h = int.parse(_heightCtrl.text.trim());
    final w = double.parse(_weightCtrl.text.trim());
    final a = int.parse(_ageCtrl.text.trim());
    provider.setProfile(g: _gender, a: a, h: h, w: w, dtype: _diabetes);
    await provider.saveToPrefs();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const MainScreen()));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('환영합니다')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('정확한 분석을 위해\n정보를 입력해주세요.', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
              const SizedBox(height: 30),
              TextFormField(controller: _ageCtrl, decoration: const InputDecoration(labelText: '나이 (세)'), keyboardType: TextInputType.number),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: TextFormField(controller: _heightCtrl, decoration: const InputDecoration(labelText: '키 (cm)'), keyboardType: TextInputType.number)),
                const SizedBox(width: 12),
                Expanded(child: TextFormField(controller: _weightCtrl, decoration: const InputDecoration(labelText: '몸무게 (kg)'), keyboardType: TextInputType.number)),
              ]),
              const SizedBox(height: 20),
              const Text("성별", style: TextStyle(color: Colors.grey)),
              Row(children: [
                ChoiceChip(label: const Text('남성'), selected: _gender == 'M', onSelected: (_) => setState(() => _gender = 'M')),
                const SizedBox(width: 10),
                ChoiceChip(label: const Text('여성'), selected: _gender == 'F', onSelected: (_) => setState(() => _gender = 'F')),
              ]),
              const SizedBox(height: 20),
              DropdownButtonFormField(
                value: _diabetes,
                items: ['1형', '2형', '임신성'].map((e) => DropdownMenuItem(value: e, child: Text(e))).toList(),
                onChanged: (v) => setState(() => _diabetes = v.toString()),
                decoration: const InputDecoration(labelText: '당뇨 유형'),
              ),
              const SizedBox(height: 40),
              ElevatedButton(
                onPressed: _onStart,
                style: ElevatedButton.styleFrom(backgroundColor: pointColor, foregroundColor: Colors.black, padding: const EdgeInsets.symmetric(vertical: 16)),
                child: const Text('시작하기', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              )
            ],
          ),
        ),
      ),
    );
  }
}

/// MainScreen: 탭 구성
class MainScreen extends StatefulWidget {
  const MainScreen({super.key});
  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int _index = 0;
  final _pages = const [HomeTab(), PredictTab(), SettingsTab()];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: _pages[_index],
      floatingActionButton: FloatingActionButton(
        backgroundColor: const Color(0xFFF7D000),
        child: const Icon(Icons.camera_alt, color: Colors.black),
        onPressed: () => setState(() => _index = 1),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      bottomNavigationBar: BottomAppBar(
        color: const Color(0xFF1E1E1E),
        shape: const CircularNotchedRectangle(),
        notchMargin: 6,
        child: SizedBox(
          height: 60,
          child: Row(
            children: [
              Expanded(child: InkWell(onTap: () => setState(() => _index = 0), child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [Icon(Icons.home, color: _index == 0 ? pointColor : Colors.white38), const Text("홈", style: TextStyle(fontSize: 10))]))),
              const SizedBox(width: 40), // FAB 자리
              Expanded(child: InkWell(onTap: () => setState(() => _index = 2), child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [Icon(Icons.settings, color: _index == 2 ? pointColor : Colors.white38), const Text("설정", style: TextStyle(fontSize: 10))]))),
            ],
          ),
        ),
      ),
    );
  }
}

/// HomeTab: 혈당 기록 및 그래프
// [수정] '자동 채우기' 버튼이 추가된 HomeTab
class HomeTab extends StatefulWidget {
  const HomeTab({super.key});
  @override
  State<HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<HomeTab> {
  DateTime _selectedDate = DateTime.now();

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context, 
      initialDate: _selectedDate, 
      firstDate: DateTime(2020), 
      lastDate: DateTime.now()
    );
    if (d != null) setState(() => _selectedDate = d);
  }

  // 기존 수동 입력 함수 (그대로 유지)
  Future<void> _showAddEntrySheet() async {
    DateTime inputDate = _selectedDate;
    TimeOfDay inputTime = TimeOfDay.now();
    final valueCtrl = TextEditingController();

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.grey[900],
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModalState) => Padding(
          padding: EdgeInsets.fromLTRB(20, 20, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('혈당 기록 추가', style: TextStyle(color: pointColor, fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 20),
              // 날짜/시간 선택 버튼 (간략화)
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.calendar_today, size: 16),
                      label: Text(DateFormat('yyyy.MM.dd').format(inputDate), style: const TextStyle(color: Colors.white)),
                      onPressed: () async {
                        final d = await showDatePicker(context: context, initialDate: inputDate, firstDate: DateTime(2020), lastDate: DateTime.now());
                        if (d != null) setModalState(() => inputDate = d);
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.access_time, size: 16),
                      label: Text(inputTime.format(context), style: const TextStyle(color: Colors.white)),
                      onPressed: () async {
                        final t = await showTimePicker(context: context, initialTime: inputTime);
                        if (t != null) setModalState(() => inputTime = t);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 15),
              TextField(
                controller: valueCtrl, keyboardType: TextInputType.number, autofocus: true,
                style: const TextStyle(color: Colors.white, fontSize: 18),
                decoration: const InputDecoration(labelText: '혈당 수치 (mg/dL)', border: OutlineInputBorder(), suffixText: 'mg/dL'),
              ),
              const SizedBox(height: 20),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: pointColor, foregroundColor: Colors.black, minimumSize: const Size(double.infinity, 50)),
                onPressed: () async {
                  final val = double.tryParse(valueCtrl.text.trim());
                  if (val == null) return;
                  final timeStr = "${inputTime.hour.toString().padLeft(2,'0')}:${inputTime.minute.toString().padLeft(2,'0')}";
                  await Provider.of<DataStore>(context, listen: false).addEntry(inputDate, timeStr, val);
                  Navigator.pop(context);
                  setState(() => _selectedDate = inputDate);
                },
                child: const Text('저장'),
              )
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = Provider.of<UserProvider>(context);
    final ds = Provider.of<DataStore>(context);
    final entries = ds.getEntriesForDate(_selectedDate);
    
    final spots = <FlSpot>[];
    if (entries.isNotEmpty) {
      for (var e in entries) {
        try {
          final parts = e['time'].split(':');
          final h = int.parse(parts[0]);
          final m = int.parse(parts[1]);
          spots.add(FlSpot(h + m / 60.0, (e['value'] as num).toDouble()));
        } catch (_) {}
      }
    } else {
      spots.add(const FlSpot(0, 0));
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          children: [
            // 헤더 (자동 채우기 버튼 포함)
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(DateFormat('yyyy-MM-dd').format(_selectedDate), style: const TextStyle(color: Colors.white70)),
                Text("${user.diabetesType} 관리 중", style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              ]),
              // ★ [추가됨] 자동 채우기 버튼
              TextButton.icon(
                onPressed: () async {
                   // DataStore에 추가된 generateTestData 호출
                   await ds.generateTestData(); 
                   setState(() {}); // 화면 갱신
                },
                icon: const Icon(Icons.flash_on, color: pointColor),
                label: const Text("자동 채우기", style: TextStyle(color: pointColor)),
              )
            ]),
            const SizedBox(height: 20),
            
            // 그래프
            Card(
              color: const Color(0xFF1E1E1E),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: SizedBox(
                  height: 200,
                  child: entries.isEmpty 
                    ? const Center(child: Text("데이터가 없습니다.", style: TextStyle(color: Colors.white30)))
                    : SimpleLineChart(spots: spots, maxX: 24, minY: 40, maxY: 300, lineColor: pointColor),
                ),
              ),
            ),
            
            const SizedBox(height: 20),
            // 기록 목록 헤더
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              const Text("기록 목록", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              TextButton.icon(
                onPressed: _showAddEntrySheet, 
                icon: const Icon(Icons.add, size: 16),
                label: const Text("수동 추가"),
                style: TextButton.styleFrom(foregroundColor: Colors.grey),
              )
            ]),
            
            // 리스트
            Expanded(
              child: entries.isEmpty
                ? const Center(child: Text("기록된 혈당이 없습니다.", style: TextStyle(color: Colors.white30)))
                : ListView.builder(
                    itemCount: entries.length,
                    itemBuilder: (context, index) {
                      final e = entries[index];
                      return Card(
                        color: const Color(0xFF2C2C2C),
                        child: ListTile(
                          leading: const Icon(Icons.access_time, color: Colors.grey),
                          title: Text(e['time'], style: const TextStyle(fontWeight: FontWeight.bold)),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text("${(e['value'] as num).toInt()} mg/dL", style: const TextStyle(color: pointColor, fontWeight: FontWeight.bold, fontSize: 16)),
                              IconButton(
                                icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 20),
                                onPressed: () => ds.removeEntry(_selectedDate, index),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
            ),
          ],
        ),
      ),
    );
  }
}

// [수정] DataStore의 '자동 채우기' 데이터를 사용하는 PredictTab
class PredictTab extends StatefulWidget {
  const PredictTab({super.key});
  @override
  State<PredictTab> createState() => _PredictTabState();
}

class _PredictTabState extends State<PredictTab> {
  bool _loading = false;
  String? _foodName;
  int? _calories;
  int? _carbs;
  double? _predicted; 
  XFile? _pickedImage;
  final ImagePicker _picker = ImagePicker();

  // 1. 서버 주소 설정
  String _getBaseUrl() {
    if (kIsWeb) return 'http://127.0.0.1:8000';
    if (Platform.isAndroid) return 'http://10.0.2.2:8000';
    return 'http://127.0.0.1:8000';
  }

  // 2. 이미지 분석 (서버 전송)
  Future<Map<String, dynamic>?> _uploadAndAnalyzeImage(XFile? image) async {
    if (image == null) return null;
    final uri = Uri.parse('${_getBaseUrl()}/analyze_image');

    try {
      var request = http.MultipartRequest('POST', uri);
      if (kIsWeb) {
        var bytes = await image.readAsBytes();
        request.files.add(http.MultipartFile.fromBytes('file', bytes, filename: 'upload.jpg'));
      } else {
        request.files.add(await http.MultipartFile.fromPath('file', image.path));
      }

      var streamedResponse = await request.send();
      var response = await http.Response.fromStream(streamedResponse);

      if (response.statusCode == 200) {
        return json.decode(utf8.decode(response.bodyBytes));
      }
    } catch (e) {
      debugPrint("이미지 분석 실패: $e");
    }
    return null;
  }

  // 3. 혈당 예측 (서버 전송)
  Future<double?> _callPredictionServer(List<double> glucoseHistory, {Map<String, dynamic>? mealInfo}) async {
    final uri = Uri.parse('${_getBaseUrl()}/predict');
    final user = Provider.of<UserProvider>(context, listen: false);
    
    final body = {
      'glucose_history': glucoseHistory,
      'age': user.age ?? 30,
      'bmi': user.bmi,
      'gender': user.gender,
      'nutrition': mealInfo,
    };

    try {
      final resp = await http.post(uri, headers: {'Content-Type': 'application/json'}, body: json.encode(body)).timeout(const Duration(seconds: 10));
      if (resp.statusCode == 200) {
        final map = json.decode(resp.body);
        return (map['result'] as num?)?.toDouble();
      }
    } catch (e) {
      debugPrint("예측 실패: $e");
    }
    return null;
  }

  // 4. 실행 (촬영 -> 분석 -> DataStore 데이터 가져오기 -> 예측)
  Future<void> _takePictureAndPredict() async {
    setState(() {
      _loading = true; _foodName = null; _predicted = null; _pickedImage = null;
    });

    final img = await _picker.pickImage(source: ImageSource.camera, maxWidth: 1024);
    if (img == null) {
      setState(() => _loading = false);
      return;
    }
    setState(() => _pickedImage = img);

    // [Step 1] 이미지 분석
    final analysis = await _uploadAndAnalyzeImage(img);
    if (analysis == null || analysis.containsKey('error')) {
      setState(() { _loading = false; _foodName = "분석 실패 (API키 확인)"; });
      return;
    }

    setState(() {
      _foodName = analysis['food_name'];
      _calories = (analysis['meal_calories'] as num).toInt();
      _carbs = (analysis['carbs'] as num).toInt();
    });

    // [Step 2] 혈당 예측
    final mealInfo = {
      'meal_calories': analysis['meal_calories'],
      'carbs': analysis['carbs'],
      'protein': analysis['protein'],
      'fat': analysis['fat'],
    };

    // ★★★ [핵심 변경] DataStore에서 '자동 채우기' 된 데이터를 가져옵니다! ★★★
    final history = Provider.of<DataStore>(context, listen: false).getRecentValues(len: 60);
    
    final pred = await _callPredictionServer(history, mealInfo: mealInfo);

    setState(() {
      _predicted = pred;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(20.0),
        child: Column(children: [
          const Text('식후 혈당 예측', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: pointColor)),
          const SizedBox(height: 20),
          GestureDetector(
            onTap: _takePictureAndPredict,
            child: Container(
              width: 180, height: 180,
              decoration: BoxDecoration(color: const Color(0xFF1E1E1E), borderRadius: BorderRadius.circular(100), border: Border.all(color: pointColor, width: 3)),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: const [Icon(Icons.camera_alt, size: 50, color: Colors.white), SizedBox(height: 10), Text('사진 찍기', style: TextStyle(color: Colors.white70))]),
            ),
          ),
          const SizedBox(height: 20),
          if (_loading) const CircularProgressIndicator(color: pointColor),
          
          if (!_loading && _foodName != null)
            Card(
              color: const Color(0xFF2C2C2C),
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Column(children: [
                  Text(_foodName!, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 5),
                  Text("$_calories kcal / 탄수화물 $_carbs g", style: const TextStyle(color: Colors.white70)),
                  const Divider(height: 30),
                  const Text("식후 2시간 예상 혈당", style: TextStyle(color: pointColor, fontSize: 14)),
                  const SizedBox(height: 5),
                  Text(_predicted != null ? "${_predicted!.toStringAsFixed(0)} mg/dL" : "예측 실패", 
                    style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold, color: pointColor)),
                ]),
              ),
            ),
        ]),
      ),
    );
  }
}

/// SettingsTab: 설정
class SettingsTab extends StatelessWidget {
  const SettingsTab({super.key});
  @override
  Widget build(BuildContext context) {
    final user = Provider.of<UserProvider>(context);
    return SafeArea(
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.person, size: 80, color: Colors.grey),
            const SizedBox(height: 20),
            Text("BMI: ${user.bmi.toStringAsFixed(1)}", style: const TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            Text("${user.age}세 | ${user.gender == 'M' ? '남성' : '여성'}", style: const TextStyle(color: Colors.grey)),
            const SizedBox(height: 40),
            ElevatedButton(
              onPressed: () async {
                final prefs = await SharedPreferences.getInstance();
                await prefs.clear();
                if(context.mounted) Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const OnboardingScreen()));
              },
              child: const Text("초기화 (처음으로)"),
            )
          ],
        ),
      ),
    );
  }
}

/// SettingsModel (더미)
class SettingsModel extends ChangeNotifier {}

/// SimpleLineChart
class SimpleLineChart extends StatelessWidget {
  final List<FlSpot> spots;
  final double minX, maxX, minY, maxY;
  final Color lineColor;

  const SimpleLineChart({required this.spots, this.minX = 0, this.maxX = 24, this.minY = 40, this.maxY = 260, this.lineColor = const Color(0xFFF7D000), super.key});

  @override
  Widget build(BuildContext context) {
    return CustomPaint(painter: _SimpleLineChartPainter(spots, minX, maxX, minY, maxY, lineColor), size: Size.infinite);
  }
}

class _SimpleLineChartPainter extends CustomPainter {
  final List<FlSpot> spots;
  final double minX, maxX, minY, maxY;
  final Color lineColor;
  _SimpleLineChartPainter(this.spots, this.minX, this.maxX, this.minY, this.maxY, this.lineColor);
  
  @override
  void paint(Canvas canvas, Size size) {
    final paintLine = Paint()..color = lineColor..strokeWidth = 2..style = PaintingStyle.stroke;
    final paintGrid = Paint()..color = Colors.white10..strokeWidth = 1..style = PaintingStyle.stroke;
    final padding = 32.0; 
    final w = size.width - padding * 1.5;
    final h = size.height - padding * 1.2;
    final textStyle = const TextStyle(color: Colors.white70, fontSize: 12);
    
    for (int i = 0; i <= 5; i++) {
      final y = padding / 2 + i * (h / 5);
      canvas.drawLine(Offset(padding, y), Offset(padding + w, y), paintGrid);
      final labelValue = maxY - (i * (maxY - minY) / 5);
      final tp = TextPainter(text: TextSpan(text: '${labelValue.toInt()}', style: textStyle), textDirection: ui.TextDirection.ltr);
      tp.layout(); tp.paint(canvas, Offset(4, y - tp.height / 2));
    }
    
    if (spots.isEmpty) return;
    final path = Path();
    for (int i = 0; i < spots.length; i++) {
      final s = spots[i];
      final dx = padding + ((s.x - minX) / (maxX - minX)) * w;
      final dy = padding / 2 + (1.0 - (s.y - minY) / (maxY - minY)) * h;
      if (i == 0) path.moveTo(dx, dy); else path.lineTo(dx, dy);
    }
    canvas.drawPath(path, paintLine);
  }
  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}