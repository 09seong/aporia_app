// lib/main.dart
// Aporia - 당뇨 관리 앱 UI 프로토타입 (Mock Data 기반)
// 모든 코드를 이 파일에 작성합니다.

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

// 앱 시작점
void main() {
  runApp(
    // Provider로 설정 상태를 전역에서 관리
    ChangeNotifierProvider(
      create: (_) => SettingsModel(),
      child: const AporiaApp(),
    ),
  );
}

// 전역 색상 상수
const Color scaffoldBg = Color(0xFF0A0E21);
const Color pointColor = Color(0xFFF7D000);

// 앱 루트 위젯
class AporiaApp extends StatelessWidget {
  const AporiaApp({super.key});

  @override
  Widget build(BuildContext context) {
    // 다크 테마 + Noto Sans KR 폰트 설정
    final baseTextTheme = GoogleFonts.notoSansKrTextTheme(ThemeData.dark().textTheme);
    return MaterialApp(
      title: 'Aporia',
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: scaffoldBg,
        primaryColor: pointColor,
        colorScheme: ThemeData.dark().colorScheme.copyWith(secondary: pointColor),
        textTheme: baseTextTheme,
      ),
      home: const MainScaffold(),
      debugShowCheckedModeBanner: false,
    );
  }
}

// 메인 스캐폴드: BottomNavigationBar와 탭들
class MainScaffold extends StatefulWidget {
  const MainScaffold({super.key});

  @override
  State<MainScaffold> createState() => _MainScaffoldState();
}

class _MainScaffoldState extends State<MainScaffold> {
  int _currentIndex = 0;
  final PageController _pageController = PageController();

  // 페이지 전환
  void _onTap(int index) {
    setState(() {
      _currentIndex = index;
      _pageController.jumpToPage(index);
    });
  }

  // 카메라(FAB) 클릭 처리: Prediction 탭으로 이동
  void _onCameraPressed() {
    _onTap(1);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // 페이지뷰로 탭 이동
      body: PageView(
        controller: _pageController,
        physics: const NeverScrollableScrollPhysics(),
        children: const [
          MonitorScreen(),
          PredictionScreen(),
          SettingsScreen(),
        ],
      ),
      // 중앙 큰 카메라 버튼을 위해 FAB 사용 (중앙에 배치)
      floatingActionButton: FloatingActionButton(
        onPressed: _onCameraPressed,
        backgroundColor: pointColor,
        elevation: 4,
        child: const Icon(Icons.camera_alt, color: Colors.black, size: 32),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      // BottomNavigationBar: 3개의 탭 (중앙은 빈 아이템 자리)
      bottomNavigationBar: BottomAppBar(
        color: Colors.grey[900]?.withOpacity(0.6),
        shape: const CircularNotchedRectangle(),
        notchMargin: 6,
        child: SizedBox(
          height: 64,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // 왼쪽 아이템 (홈)
              Expanded(
                child: InkWell(
                  onTap: () => _onTap(0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.show_chart, color: _currentIndex == 0 ? pointColor : Colors.white70),
                      const SizedBox(height: 4),
                      Text('홈', style: TextStyle(color: _currentIndex == 0 ? pointColor : Colors.white70)),
                    ],
                  ),
                ),
              ),
              // 가운데는 FAB 때문에 빈 공간
              const Expanded(child: SizedBox()),
              // 오른쪽 아이템 (설정)
              Expanded(
                child: InkWell(
                  onTap: () => _onTap(2),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.person, color: _currentIndex == 2 ? pointColor : Colors.white70),
                      const SizedBox(height: 4),
                      Text('설정', style: TextStyle(color: _currentIndex == 2 ? pointColor : Colors.white70)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// -----------------------------
// Mock Data & Utilities
// -----------------------------

// 24시간 혈당을 나타내는 mock 데이터 생성 함수 (시간별 24개)
List<FlSpot> generateMockGlucoseSpots() {
  final rnd = Random(42);
  // 시간은 0..23을 X축으로 사용
  List<FlSpot> spots = List.generate(24, (i) {
    // 기본값 80~160 사이, 특정 시간대에 급상승/하강을 추가
    double base = (90 + rnd.nextInt(60)).toDouble(); // 90 ~ 149
    // 아침/식후 패턴 추가
    if (i == 8) base += 30; // 아침 식후
    if (i == 13) base += 50; // 점심 식후
    if (i == 19) base += 40; // 저녁 식후
    // 가끔 고혈당 영역 (>=180)
    if (rnd.nextDouble() > 0.92) base += 60;
    return FlSpot(i.toDouble(), base);
  });
  return spots;
}

// 평균 계산 유틸
double averageFromSpots(List<FlSpot> spots) {
  if (spots.isEmpty) return 0;
  return spots.map((s) => s.y).reduce((a, b) => a + b) / spots.length;
}

// 최대값 유틸
double maxFromSpots(List<FlSpot> spots) {
  if (spots.isEmpty) return 0;
  return spots.map((s) => s.y).reduce(max);
}

// -----------------------------
// Monitor Screen (홈)
// -----------------------------
// Replace MonitorScreen (Stateless) with Stateful version to allow adding readings
class MonitorScreen extends StatefulWidget {
  const MonitorScreen({super.key});

  @override
  State<MonitorScreen> createState() => _MonitorScreenState();
}

class _MonitorScreenState extends State<MonitorScreen> {
  late List<FlSpot> _spots;

  @override
  void initState() {
    super.initState();
    _spots = generateMockGlucoseSpots();
  }

  Future<void> _showAddReadingSheet() async {
    final valueCtrl = TextEditingController();
    int selectedHour = DateTime.now().hour;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.grey[900],
      builder: (ctx) {
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: StatefulBuilder(builder: (context, setModalState) {
            return Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('혈당 입력', style: TextStyle(color: pointColor, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Text('시간: ', style: TextStyle(color: Colors.white70)),
                      const SizedBox(width: 8),
                      DropdownButton<int>(
                        value: selectedHour,
                        dropdownColor: Colors.grey[900],
                        style: const TextStyle(color: Colors.white),
                        items: List.generate(24, (i) => DropdownMenuItem(value: i, child: Text('$i시'))),
                        onChanged: (h) {
                          if (h == null) return;
                          setModalState(() => selectedHour = h);
                        },
                      ),
                      const Spacer(),
                      SizedBox(
                        width: 120,
                        child: TextField(
                          controller: valueCtrl,
                          keyboardType: TextInputType.numberWithOptions(decimal: false),
                          style: const TextStyle(color: Colors.white),
                          decoration: const InputDecoration(
                            labelText: 'mg/dL',
                            labelStyle: TextStyle(color: Colors.white54),
                            enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Colors.white10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: const Text('취소'),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(backgroundColor: pointColor, foregroundColor: Colors.black),
                        onPressed: () {
                          final text = valueCtrl.text.trim();
                          final parsed = double.tryParse(text);
                          if (parsed == null) {
                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('올바른 숫자를 입력하세요.')));
                            return;
                          }
                          setState(() {
                            // replace the spot for the selected hour
                            _spots[selectedHour] = FlSpot(selectedHour.toDouble(), parsed);
                          });
                          Navigator.of(ctx).pop();
                          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('혈당이 추가/수정되었습니다.')));
                        },
                        child: const Text('저장'),
                      ),
                    ],
                  ),
                ],
              ),
            );
          }),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final avg = averageFromSpots(_spots);
    final maxVal = maxFromSpots(_spots);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          children: [
            // 타이틀: 오른쪽에 날짜 + 추가 버튼
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('모니터', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: pointColor)),
                Row(
                  children: [
                    Text(DateFormat('yyyy.MM.dd').format(DateTime.now()), style: const TextStyle(color: Colors.white70)),
                    const SizedBox(width: 8),
                    IconButton(
                      onPressed: _showAddReadingSheet,
                      icon: Icon(Icons.add_circle_outline, color: pointColor),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 16),
            // 24시간 라인 차트
            Expanded(
              child: Card(
                color: Colors.grey[850],
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                child: Padding(
                  padding: const EdgeInsets.all(12.0),
                  child: LineChart(
                    LineChartData(
                      minX: 0,
                      maxX: 23,
                      minY: 40,
                      maxY: 260,
                      gridData: FlGridData(
                        show: true,
                        drawVerticalLine: true,
                        horizontalInterval: 40,
                        verticalInterval: 3,
                        getDrawingHorizontalLine: (value) =>
                            FlLine(color: Colors.white10, strokeWidth: 1),
                        getDrawingVerticalLine: (value) =>
                            FlLine(color: Colors.white10, strokeWidth: 1),
                      ),
                      titlesData: FlTitlesData(
                        leftTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: 40,
                            interval: 40,
                            getTitlesWidget: (value, meta) {
                              return Text('${value.toInt()}', style: const TextStyle(color: Colors.white70, fontSize: 12));
                            },
                          ),
                        ),
                        bottomTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            interval: 3,
                            getTitlesWidget: (value, meta) {
                              int v = value.toInt();
                              return Text('$v시', style: const TextStyle(color: Colors.white70, fontSize: 12));
                            },
                          ),
                        ),
                        rightTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        topTitles: AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      ),
                      rangeAnnotations: RangeAnnotations(
                        horizontalRangeAnnotations: [
                          HorizontalRangeAnnotation(
                            y1: 180,
                            y2: 260,
                            color: Colors.redAccent.withOpacity(0.12),
                          ),
                        ],
                      ),
                      lineBarsData: [
                        LineChartBarData(
                          spots: _spots,
                          isCurved: true,
                          color: pointColor,
                          barWidth: 3,
                          dotData: FlDotData(show: false),
                          belowBarData: BarAreaData(
                            show: true,
                            color: pointColor.withOpacity(0.12),
                          ),
                        ),
                      ],
                      borderData: FlBorderData(show: false),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            // 오늘의 최고, 평균 카드
            Row(
              children: [
                Expanded(
                  child: _InfoCard(
                    title: '오늘의 최고 혈당',
                    value: '${maxVal.toInt()} mg/dL',
                    icon: Icons.trending_up,
                    color: Colors.redAccent,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _InfoCard(
                    title: '평균 혈당',
                    value: '${avg.toInt()} mg/dL',
                    icon: Icons.calculate,
                    color: pointColor,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }
}

// 카드 위젯: 작은 인포 카드
class _InfoCard extends StatelessWidget {
  final String title;
  final String value;
  final IconData icon;
  final Color color;

  const _InfoCard({required this.title, required this.value, required this.icon, required this.color, super.key});

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Colors.grey[850],
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14.0, horizontal: 12),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: color,
              child: Icon(icon, color: Colors.black),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                  const SizedBox(height: 6),
                  Text(value, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// -----------------------------
// Prediction Screen (식후 예측)
// -----------------------------
class PredictionScreen extends StatefulWidget {
  const PredictionScreen({super.key});

  @override
  State<PredictionScreen> createState() => _PredictionScreenState();
}

class _PredictionScreenState extends State<PredictionScreen> {
  bool _isAnalyzing = false;
  bool _hasResult = false;
  XFile? _pickedImage;

  // 이미지 선택(카메라) 모의 로직
  Future<void> _simulatePickImage() async {
    setState(() {
      _isAnalyzing = false;
      _hasResult = false;
    });

    final picker = ImagePicker();

    try {
      // 실제 image_picker 호출을 시도 (플랫폼에 따라 동작)
      final XFile? image = await picker.pickImage(source: ImageSource.camera, maxWidth: 1024);
      // image가 null이면 취소된 것 -> 대신 모의 이미지를 생성한 것처럼 처리
      _pickedImage = image;
    } catch (e) {
      // 예외가 발생하면 UI만 동작하도록 null 처리 (실제 카메라 호출 실패 가능)
      _pickedImage = null;
    }

    // 이미지 선택 또는 취소 후, 분석 UI 시뮬레이션
    setState(() {
      _isAnalyzing = true;
      _hasResult = false;
    });

    // 3초간 분석 중 표시
    await Future.delayed(const Duration(seconds: 3));

    // 분석 종료, 결과 표시
    setState(() {
      _isAnalyzing = false;
      _hasResult = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(18.0),
        child: Column(
          children: [
            Text('식후 예측', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: pointColor)),
            const SizedBox(height: 16),
            Expanded(
              child: Column(
                children: [
                  // 카메라 버튼 설명
                  const Text(
                    '식전/식후 음식 사진을 찍어 식후 2시간 혈당 예측을 받아보세요.',
                    style: TextStyle(color: Colors.white70),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 18),
                  // 큰 카메라 버튼 (중복으로 넣어도 FAB가 중심 역할을 하므로 여기도 제공)
                  GestureDetector(
                    onTap: _simulatePickImage,
                    child: Container(
                      width: 160,
                      height: 160,
                      decoration: BoxDecoration(
                        color: Colors.grey[900],
                        borderRadius: BorderRadius.circular(100),
                        border: Border.all(color: pointColor, width: 3),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.camera_alt, color: pointColor, size: 48),
                          const SizedBox(height: 8),
                          const Text('사진 찍기', style: TextStyle(color: Colors.white70)),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  // 이미지 미리보기 (선택된 경우)
                  if (_pickedImage != null)
                    Card(
                      color: Colors.grey[850],
                      child: Padding(
                        padding: const EdgeInsets.all(8.0),
                        child: Row(
                          children: [
                            // 작은 썸네일 (실제 파일 경로를 보여줄 수 있음)
                            Container(
                              width: 60,
                              height: 60,
                              color: Colors.black12,
                              child: const Icon(Icons.image, color: Colors.white24, size: 36),
                            ),
                            const SizedBox(width: 12),
                            Expanded(child: Text('선택된 사진: ${_pickedImage!.name}', style: const TextStyle(color: Colors.white70))),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 18),
                  // 분석 중 인디케이터
                  if (_isAnalyzing)
                    Column(
                      children: const [
                        CircularProgressIndicator(color: pointColor),
                        SizedBox(height: 12),
                        Text('AI 분석 중...', style: TextStyle(color: Colors.white70)),
                      ],
                    ),
                  // 결과 카드
                  if (_hasResult) _ResultCard(),
                  // 안내 텍스트
                  const Spacer(),
                  const Text('※ 실제 서버와의 통신은 하지 않습니다. 결과는 Mock 데이터입니다.', style: TextStyle(color: Colors.white38, fontSize: 12)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// 결과 카드: 고정된 예측 문구
class _ResultCard extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Card(
      color: Colors.grey[850],
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 18.0, horizontal: 16),
        child: Column(
          children: [
            Row(
              children: [
                Icon(Icons.analytics, color: pointColor),
                const SizedBox(width: 12),
                const Text('분석 결과', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 12),
            // 결과 텍스트 (요구사항에 맞는 고정 결과)
            const Text(
              '식후 2시간 예상 혈당: 195 mg/dL (주의 단계)',
              style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            const Text('권장: 식사 조절 및 필요 시 의료진 상담을 권장합니다.', style: TextStyle(color: Colors.white70)),
          ],
        ),
      ),
    );
  }
}

// -----------------------------
// Settings Screen (설정)
// -----------------------------

// Settings 모델 (Provider로 관리)
class SettingsModel extends ChangeNotifier {
  String diabetesType = '2형';
  RangeValues targetRange = const RangeValues(80, 140);

  // 추가된 개인 정보 필드
  String gender = '선택안함';
  int age = 30;
  int height = 170; // cm
  double weight = 70.0; // kg

  void setDiabetesType(String type) {
    diabetesType = type;
    notifyListeners();
  }

  void setTargetRange(RangeValues range) {
    targetRange = range;
    notifyListeners();
  }

  // 개인 정보 setter들
  void setGender(String g) {
    gender = g;
    notifyListeners();
  }

  void setAge(int a) {
    age = a;
    notifyListeners();
  }

  void setHeight(int h) {
    height = h;
    notifyListeners();
  }

  void setWeight(double w) {
    weight = w;
    notifyListeners();
  }

  // 저장 시에는 실제 백엔드 호출이 아닌 SnackBar만 표시
  void save(BuildContext context) {
    // 예: 로컬에 저장하는 흉내
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('설정이 저장되었습니다.')),
    );
    notifyListeners();
  }
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  // 드롭다운 옵션
  final List<String> diabetesOptions = ['1형', '2형', '임신성 당뇨'];

  @override
  Widget build(BuildContext context) {
    final model = Provider.of<SettingsModel>(context);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(18.0),
        child: Column(
          children: [
            Text('설정', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: pointColor)),
            const SizedBox(height: 16),
            // 당뇨 유형 Dropdown
            Card(
              color: Colors.grey[850],
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12.0, horizontal: 12),
                child: Row(
                  children: [
                    const Icon(Icons.medical_information, color: Colors.white70),
                    const SizedBox(width: 12),
                    Expanded(child: Text('당뇨 유형', style: TextStyle(color: Colors.white70))),
                    DropdownButton<String>(
                      value: model.diabetesType,
                      dropdownColor: Colors.grey[900],
                      style: const TextStyle(color: Colors.white),
                      underline: const SizedBox(),
                      items: diabetesOptions.map((e) => DropdownMenuItem(value: e, child: Text(e))).toList(),
                      onChanged: (val) {
                        if (val != null) model.setDiabetesType(val);
                      },
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            // 목표 혈당 범위 RangeSlider
            Card(
              color: Colors.grey[850],
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12.0, horizontal: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.speed, color: Colors.white70),
                        const SizedBox(width: 12),
                        const Expanded(child: Text('목표 혈당 범위 (mg/dL)', style: TextStyle(color: Colors.white70))),
                        Text('${model.targetRange.start.toInt()} - ${model.targetRange.end.toInt()}', style: const TextStyle(color: Colors.white)),
                      ],
                    ),
                    const SizedBox(height: 12),
                    RangeSlider(
                      values: model.targetRange,
                      min: 40,
                      max: 260,
                      divisions: 44,
                      activeColor: pointColor,
                      inactiveColor: Colors.white10,
                      labels: RangeLabels(
                        '${model.targetRange.start.toInt()}',
                        '${model.targetRange.end.toInt()}',
                      ),
                      onChanged: (range) => model.setTargetRange(range),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 18),

            // 개인 정보 카드 (성별, 나이, 키, 몸무게)
            Card(
              color: Colors.grey[850],
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12.0, horizontal: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.person, color: Colors.white70),
                        const SizedBox(width: 12),
                        const Expanded(child: Text('개인 정보', style: TextStyle(color: Colors.white70))),
                        Text(model.gender, style: const TextStyle(color: Colors.white70)),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        // 성별 드롭다운
                        Expanded(
                          child: DropdownButton<String>(
                            value: model.gender,
                            dropdownColor: Colors.grey[900],
                            style: const TextStyle(color: Colors.white),
                            items: const [
                              DropdownMenuItem(value: '선택안함', child: Text('선택안함')),
                              DropdownMenuItem(value: '남성', child: Text('남성')),
                              DropdownMenuItem(value: '여성', child: Text('여성')),
                            ],
                            onChanged: (v) {
                              if (v != null) model.setGender(v);
                            },
                          ),
                        ),
                        const SizedBox(width: 12),
                        // 나이 입력
                        Expanded(
                          child: TextFormField(
                            initialValue: model.age.toString(),
                            keyboardType: TextInputType.number,
                            style: const TextStyle(color: Colors.white),
                            decoration: const InputDecoration(
                              labelText: '나이',
                              labelStyle: TextStyle(color: Colors.white54),
                              enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Colors.white10)),
                            ),
                            onChanged: (s) {
                              final v = int.tryParse(s);
                              if (v != null) model.setAge(v);
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        // 키 입력
                        Expanded(
                          child: TextFormField(
                            initialValue: model.height.toString(),
                            keyboardType: TextInputType.number,
                            style: const TextStyle(color: Colors.white),
                            decoration: const InputDecoration(
                              labelText: '키 (cm)',
                              labelStyle: TextStyle(color: Colors.white54),
                              enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Colors.white10)),
                            ),
                            onChanged: (s) {
                              final v = int.tryParse(s);
                              if (v != null) model.setHeight(v);
                            },
                          ),
                        ),
                        const SizedBox(width: 12),
                        // 몸무게 입력
                        Expanded(
                          child: TextFormField(
                            initialValue: model.weight.toString(),
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            style: const TextStyle(color: Colors.white),
                            decoration: const InputDecoration(
                              labelText: '몸무게 (kg)',
                              labelStyle: TextStyle(color: Colors.white54),
                              enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Colors.white10)),
                            ),
                            onChanged: (s) {
                              final v = double.tryParse(s);
                              if (v != null) model.setWeight(v);
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 18),
            // 저장 버튼
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: pointColor,
                foregroundColor: Colors.black,
                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 24),
              ),
              onPressed: () {
                model.save(context);
              },
              icon: const Icon(Icons.save),
              label: const Text('저장'),
            ),
            const SizedBox(height: 12),
            const Spacer(),
            const Text('설정은 로컬 Mock 저장으로 동작합니다.', style: TextStyle(color: Colors.white38, fontSize: 12)),
          ],
        ),
      ),
    );
  }
}