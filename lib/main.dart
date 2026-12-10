import 'package:material_ui/material_ui.dart';

import 'app_colors.dart';
import 'ui/tracking_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CustomerDemoApp());
}

class CustomerDemoApp extends StatelessWidget {
  const CustomerDemoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'RideX Track',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: AppColors.primary, useMaterial3: true),
      home: const TrackingScreen(),
    );
  }
}
