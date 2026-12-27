import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'device_info.dart';
import 'src/rust/api/engine.dart';

/// Shows the oldest open question above every screen. It goes away by itself
/// when the other device does.
class QuestionLayer extends StatelessWidget {
  const QuestionLayer({required this.state, required this.child, super.key});

  final AppState state;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) {
        final question = state.questions.firstOrNull;
        // Can wait, unlike the questions of other devices.
        final twin = question == null ? state.oldTwin : null;
        final asking = question != null || twin != null;
        return Stack(
          children: [
            // The screen below cannot be reached by keyboard or screen reader.
            ExcludeFocus(
              excluding: asking,
              child: ExcludeSemantics(excluding: asking, child: child),
            ),
            if (asking)
              const ModalBarrier(dismissible: false, color: Colors.black54),
            if (question != null)
              _Question(
                key: ValueKey(question.number),
                question: question,
                onAnswer: (yes) => state.answer(question, yes),
              ),
            if (twin != null)
              _TwinQuestion(
                key: ValueKey(twin.id),
                device: twin,
                onAnswer: (yes) => state.answerAboutTwin(twin, replace: yes),
              ),
          ],
        );
      },
    );
  }
}

/// Asks whether a newly paired device takes the place of one with its name.
class _TwinQuestion extends StatelessWidget {
  const _TwinQuestion({
    required this.device,
    required this.onAnswer,
    super.key,
  });

  final Device device;
  final void Function(bool yes) onAnswer;

  @override
  Widget build(BuildContext context) => AlertDialog(
    icon: const Icon(Icons.devices),
    title: Text('This looks like your old ${device.name}. Replace it?'),
    scrollable: true,
    content: Text(
      'You have just paired a device with the same name. The old entry '
      '(${shortId(device)}) is not nearby. If you replace it, only the old '
      'entry is removed, and transfers with it end. If these are two '
      'devices, keep both.',
    ),
    actions: [
      TextButton(
        onPressed: () => onAnswer(false),
        child: const Text('Keep both'),
      ),
      FilledButton(
        onPressed: () => onAnswer(true),
        child: const Text('Replace'),
      ),
    ],
  );
}

class _Question extends StatelessWidget {
  const _Question({required this.question, required this.onAnswer, super.key});

  final AppEvent question;
  final void Function(bool yes) onAnswer;

  @override
  Widget build(BuildContext context) {
    final String title, yes, no;
    final Widget content;
    if (question.kind == EventKind.offerQuestion) {
      final more = question.count - question.items.length;
      final what = question.count == 1 ? 'a file' : '${question.count} files';
      title = '${question.peer} wants to send you $what';
      yes = 'Accept';
      no = 'Decline';
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${formatBytes(question.bytes.toInt())} in total'),
          const SizedBox(height: 12),
          for (final name in question.items) Text(name),
          if (more > 0) Text('and $more more'),
        ],
      );
    } else if (question.text.isNotEmpty) {
      title = 'Is this code the same on both devices?';
      yes = 'It matches';
      no = 'It is different';
      content = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(question.text, style: Theme.of(context).textTheme.displayMedium),
          const SizedBox(height: 12),
          Text(
            'Compare it with the screen of "${question.peer}". If it is '
            'different, someone may be trying to get in between.',
          ),
        ],
      );
    } else {
      title = 'Pair with "${question.peer}"?';
      yes = 'Pair';
      no = 'Do not pair';
      content = const Text('It can then offer to send you files.');
    }
    return AlertDialog(
      icon: Icon(
        question.kind == EventKind.offerQuestion
            ? Icons.download
            : Icons.phonelink_lock,
      ),
      title: Text(title),
      scrollable: true,
      content: content,
      // Neither answer is focused, so that Enter does not choose one.
      actions: [
        TextButton(onPressed: () => onAnswer(false), child: Text(no)),
        FilledButton(onPressed: () => onAnswer(true), child: Text(yes)),
      ],
    );
  }
}
