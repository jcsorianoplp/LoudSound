import 'package:material_ui/material_ui.dart';
import 'package:loudsound_app/core/theme/loudsound_theme.dart';
import 'package:loudsound_app/features/lobby/lobby_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LoudSoundApp());
}

class LoudSoundApp extends StatelessWidget {
  const LoudSoundApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'LoudSound',
      debugShowCheckedModeBanner: false,
      theme: buildLoudSoundTheme(),
      home: const LobbyScreen(),
    );
  }
}
