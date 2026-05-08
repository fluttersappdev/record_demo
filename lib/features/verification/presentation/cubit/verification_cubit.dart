import 'package:flutter_bloc/flutter_bloc.dart';

enum VerificationStage {
  standby,
  blinkToStart,
  recordingStraight,
  recordingLeft,
  recordingRight,
  readingText,
  completed,
  failed
}

class VerificationState {
  final VerificationStage stage;
  final String message;
  final int secondsRemaining;
  final String randomText;
  final String? error;

  VerificationState({
    required this.stage,
    required this.message,
    this.secondsRemaining = 5,
    this.randomText = '',
    this.error,
  });

  VerificationState copyWith({
    VerificationStage? stage,
    String? message,
    int? secondsRemaining,
    String? randomText,
    String? error,
  }) {
    return VerificationState(
      stage: stage ?? this.stage,
      message: message ?? this.message,
      secondsRemaining: secondsRemaining ?? this.secondsRemaining,
      randomText: randomText ?? this.randomText,
      error: error,
    );
  }
}

class VerificationCubit extends Cubit<VerificationState> {
  VerificationCubit() : super(VerificationState(
    stage: VerificationStage.standby,
    message: 'Initializing camera...',
  ));

  void startBlinkStage() {
    emit(state.copyWith(
      stage: VerificationStage.blinkToStart,
      message: 'Blink your eyes to start recording',
    ));
  }

  void startStraightStage() {
    emit(state.copyWith(
      stage: VerificationStage.recordingStraight,
      message: 'Look straight and hold still',
      secondsRemaining: 5,
    ));
  }

  void startLeftStage() {
    emit(state.copyWith(
      stage: VerificationStage.recordingLeft,
      message: 'Turn your head left',
      secondsRemaining: 5,
    ));
  }

  void startRightStage() {
    emit(state.copyWith(
      stage: VerificationStage.recordingRight,
      message: 'Turn your head right',
      secondsRemaining: 5,
    ));
  }

  void startReadingStage(String text) {
    emit(state.copyWith(
      stage: VerificationStage.readingText,
      message: 'Read the text below',
      randomText: text,
      secondsRemaining: 5,
    ));
  }

  void updateTimer(int seconds) {
    emit(state.copyWith(secondsRemaining: seconds));
  }

  void setError(String? error) {
    String message = error ?? _getDefaultMessageForStage(state.stage);
    emit(state.copyWith(message: message, error: error));
  }

  String _getDefaultMessageForStage(VerificationStage stage) {
    switch (stage) {
      case VerificationStage.blinkToStart:
        return 'Blink your eyes to start recording';
      case VerificationStage.recordingStraight:
        return 'Look straight and hold still';
      case VerificationStage.recordingLeft:
        return 'Turn your head left';
      case VerificationStage.recordingRight:
        return 'Turn your head right';
      case VerificationStage.readingText:
        return 'Read the text below';
      default:
        return '';
    }
  }

  void complete() {
    emit(state.copyWith(stage: VerificationStage.completed, message: 'Processing...'));
  }
}
