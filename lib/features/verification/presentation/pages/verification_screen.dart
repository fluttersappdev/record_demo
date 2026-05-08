import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record_demo/core/theme/app_theme.dart';
import 'package:record_demo/features/verification/presentation/cubit/verification_cubit.dart';
import 'package:record_demo/features/verification/presentation/pages/success_screen.dart';
import 'package:gallery_saver_plus/gallery_saver.dart';
import 'package:flutter_tts/flutter_tts.dart';

class VerificationScreen extends StatefulWidget {
  const VerificationScreen({super.key});

  @override
  State<VerificationScreen> createState() => _VerificationScreenState();
}

class _VerificationScreenState extends State<VerificationScreen> {
  CameraController? _cameraController;
  late FaceDetector _faceDetector;
  bool _isBusy = false;
  bool _isRecording = false;
  bool _isCameraHardwareFlipped = false;
  bool _isSaving = false;
  Timer? _timer;
  int _timerSeconds = 5;
  
  // TTS Logic
  late FlutterTts _flutterTts;
  String _lastSpokenAlert = '';
  DateTime? _lastAlertSpeakTime;
  
  final List<String> _randomTexts = ['ABCDE', '12345', 'FGHIJ', '67890', 'KLMNO'];
  late String _currentRandomText;

  // Verification Logic State
  double? _lastHeadY;
  bool _isBlinking = false;
  String _alertMessage = '';
  DateTime? _lastProcessTime;
  bool _isActionCorrect = true;
  bool _isVideoPaused = false;

  @override
  void initState() {
    super.initState();
    _currentRandomText = _randomTexts[math.Random().nextInt(_randomTexts.length)];
    _faceDetector = FaceDetector(
      options: FaceDetectorOptions(
        enableClassification: true,
        enableTracking: true,
        performanceMode: FaceDetectorMode.fast,
      ),
    );
    _initTts();
    _initializeCamera();
  }

  Future<void> _initTts() async {
    _flutterTts = FlutterTts();
    await _flutterTts.setLanguage("en-US");
    await _flutterTts.setSpeechRate(0.5);
    await _flutterTts.setVolume(1.0);
    await _flutterTts.setPitch(1.0);
    
    // Speak initial instruction
    _speak("Blink your eyes to start recording");
  }

  Future<void> _speak(String text) async {
    if (text.isEmpty) return;
    await _flutterTts.speak(text);
  }

  Future<void> _initializeCamera() async {
    final cameras = await availableCameras();
    final frontCamera = cameras.firstWhere(
      (camera) => camera.lensDirection == CameraLensDirection.front,
    );

    _cameraController = CameraController(
      frontCamera,
      ResolutionPreset.high,
      enableAudio: true,
      imageFormatGroup: Platform.isAndroid
          ? ImageFormatGroup.yuv420
          : ImageFormatGroup.bgra8888,
    );

    try {
      await _cameraController!.initialize();
      if (!mounted) return;
      
      // Lock capture orientation to portrait to prevent rotation when recording starts
      await _cameraController!.lockCaptureOrientation(DeviceOrientation.portraitUp);
      
      context.read<VerificationCubit>().startBlinkStage();
      
      // Start streaming for blink detection
      _cameraController!.startImageStream(_processCameraImage);
      setState(() {});
    } catch (e) {
      debugPrint('Error initializing camera: $e');
    }
  }

  void _processCameraImage(CameraImage image) async {
    if (_isBusy || !mounted) return;
    
    // Ultra-stable throttle: only 3 frames per second
    final now = DateTime.now();
    if (_lastProcessTime != null && now.difference(_lastProcessTime!).inMilliseconds < 333) {
      return;
    }
    _lastProcessTime = now;
    debugPrint('[HEARTBEAT] Camera Frame Received');

    _isBusy = true;

    try {
      final faces = await _detectFaces(image);
      final cubit = context.read<VerificationCubit>();
      final stage = cubit.state.stage;

      if (faces.isNotEmpty) {
        final face = faces.first;
        _lastHeadY = face.headEulerAngleY;
        
        // Detailed Logging
        debugPrint('Stage: $stage | Head Y: ${_lastHeadY?.toStringAsFixed(1)} | L-Eye: ${face.leftEyeOpenProbability?.toStringAsFixed(2)} | R-Eye: ${face.rightEyeOpenProbability?.toStringAsFixed(2)}');

        if (stage == VerificationStage.blinkToStart) {
          if (face.leftEyeOpenProbability != null && face.rightEyeOpenProbability != null) {
            // Blink detection
            if (face.leftEyeOpenProbability! < 0.25 && face.rightEyeOpenProbability! < 0.25) {
              if (!_isBlinking) {
                _isBlinking = true;
                debugPrint('ACTION: Blink Detected! Triggering sequence...');
                _startRecordingSequence();
              }
            } else if (face.leftEyeOpenProbability! > 0.7 && face.rightEyeOpenProbability! > 0.7) {
              _isBlinking = false;
            }
          }
        } else {
          bool wasActionCorrect = _isActionCorrect;
          _isActionCorrect = _validateCurrentStage(face, stage);
          _handleVideoPauseResume(wasActionCorrect, _isActionCorrect, stage);
        }
      } else {
        debugPrint('Stage: $stage | No Face Detected');
        if (stage != VerificationStage.blinkToStart && stage != VerificationStage.completed) {
          bool wasActionCorrect = _isActionCorrect;
          _isActionCorrect = false;
          _handleVideoPauseResume(wasActionCorrect, false, stage);
          if (_alertMessage != 'Face not detected! Please look at the camera.') {
            setState(() {
              _alertMessage = 'Face not detected! Please look at the camera.';
            });
          }
        }
      }
    } catch (e) {
      debugPrint('Detection error: $e');
    } finally {
      _isBusy = false;
    }
  }

  Future<void> _handleVideoPauseResume(bool wasCorrect, bool isCorrect, VerificationStage stage) async {
    if (stage == VerificationStage.readingText) return;

    if (wasCorrect && !isCorrect && !_isVideoPaused) {
      _isVideoPaused = true;
      try {
        await _cameraController!.pauseVideoRecording();
      } catch (e) {
        debugPrint('Error pausing video: $e');
      }
    } else if (!wasCorrect && isCorrect && _isVideoPaused) {
      _isVideoPaused = false;
      try {
        await _cameraController!.resumeVideoRecording();
      } catch (e) {
        debugPrint('Error resuming video: $e');
      }
    }
  }

  bool _validateCurrentStage(Face face, VerificationStage stage) {
    String newAlert = '';
    bool correct = true;
    
    if (stage == VerificationStage.recordingLeft) {
      if (face.headEulerAngleY! < 18) {
        newAlert = 'Please turn your head to the LEFT';
        correct = false;
      }
    } else if (stage == VerificationStage.recordingRight) {
      if (face.headEulerAngleY! > -18) {
        newAlert = 'Please turn your head to the RIGHT';
        correct = false;
      }
    } else if (stage == VerificationStage.recordingStraight) {
      if (face.headEulerAngleY!.abs() > 10) {
        newAlert = 'Please look STRAIGHT';
        correct = false;
      }
    }

    if (newAlert != _alertMessage) {
      setState(() {
        _alertMessage = newAlert;
      });
      
      // Throttle alert speech to avoid spamming
      final now = DateTime.now();
      if (newAlert.isNotEmpty && 
          (newAlert != _lastSpokenAlert || 
           _lastAlertSpeakTime == null || 
           now.difference(_lastAlertSpeakTime!).inSeconds > 3)) {
        _speak(newAlert);
        _lastSpokenAlert = newAlert;
        _lastAlertSpeakTime = now;
      }
    }
    return correct;
  }

  Future<List<Face>> _detectFaces(CameraImage image) async {
    if (image.planes.isEmpty) return [];

    InputImageRotation rotation = InputImageRotation.rotation270deg;
    if (_cameraController != null) {
      final int sensorOrientation = _cameraController!.description.sensorOrientation;
      final rot = InputImageRotationValue.fromRawValue(sensorOrientation);
      if (rot != null) {
        rotation = rot;
      }
    }

    InputImage? inputImage;

    try {
      if (Platform.isAndroid) {
        // Handle YUV420 to NV21 conversion
        if (image.format.group == ImageFormatGroup.yuv420 || image.format.raw == 35) {
          final width = image.width;
          final height = image.height;
          final ySize = width * height;
          final uvSize = (width * height) ~/ 4;
          final nv21Buffer = Uint8List(ySize + uvSize * 2);

          final yPlane = image.planes[0];
          final uPlane = image.planes[1];
          final vPlane = image.planes[2];

          // Copy Y plane
          int dstIndex = 0;
          int srcIndex = 0;
          for (int y = 0; y < height; y++) {
            final bytesToCopy = width < yPlane.bytesPerRow ? width : yPlane.bytesPerRow;
            final endIndex = srcIndex + bytesToCopy;
            if (endIndex <= yPlane.bytes.length && dstIndex + bytesToCopy <= nv21Buffer.length) {
              nv21Buffer.setRange(dstIndex, dstIndex + bytesToCopy, yPlane.bytes, srcIndex);
            }
            dstIndex += width;
            srcIndex += yPlane.bytesPerRow;
          }

          // Interleave U and V planes into NV21 (V then U)
          final uvWidth = width ~/ 2;
          final uvHeight = height ~/ 2;
          dstIndex = ySize;
          for (int y = 0; y < uvHeight; y++) {
            for (int x = 0; x < uvWidth; x++) {
              final uvIndex = y * uPlane.bytesPerRow ~/ 2 + x;
              if (uvIndex < vPlane.bytes.length && dstIndex < nv21Buffer.length - 1) {
                nv21Buffer[dstIndex++] = vPlane.bytes[uvIndex];
              } else {
                nv21Buffer[dstIndex++] = 128;
              }
              if (uvIndex < uPlane.bytes.length && dstIndex < nv21Buffer.length) {
                nv21Buffer[dstIndex++] = uPlane.bytes[uvIndex];
              } else {
                nv21Buffer[dstIndex++] = 128;
              }
            }
          }

          inputImage = InputImage.fromBytes(
            bytes: nv21Buffer,
            metadata: InputImageMetadata(
              size: Size(width.toDouble(), height.toDouble()),
              rotation: rotation,
              format: InputImageFormat.nv21,
              bytesPerRow: yPlane.bytesPerRow,
            ),
          );
        }
      }
      
      // Fallback or iOS
      if (inputImage == null) {
        final WriteBuffer allBytes = WriteBuffer();
        for (final Plane plane in image.planes) {
          allBytes.putUint8List(plane.bytes);
        }
        final bytes = allBytes.done().buffer.asUint8List();
        
        final format = InputImageFormatValue.fromRawValue(image.format.raw) ??
            (Platform.isAndroid ? InputImageFormat.nv21 : InputImageFormat.bgra8888);

        inputImage = InputImage.fromBytes(
          bytes: bytes,
          metadata: InputImageMetadata(
            size: Size(image.width.toDouble(), image.height.toDouble()),
            rotation: rotation,
            format: format,
            bytesPerRow: image.planes[0].bytesPerRow,
          ),
        );
      }
      
      return await _faceDetector.processImage(inputImage);
    } catch (e) {
      debugPrint('Image conversion error: $e');
      return [];
    }
  }

  Future<void> _startRecordingSequence() async {
    if (_isRecording) return;
    
    try {
      // Stop initial image stream
      await _cameraController!.stopImageStream();
      
      // Give CameraX time to safely teardown the stream and rebind use-cases to prevent preview rotation bug on Android
      await Future.delayed(const Duration(milliseconds: 500));
      
      // Start video recording with image stream callback
      await _cameraController!.startVideoRecording(
        onAvailable: _processCameraImage,
      );

      if (mounted) {
        setState(() {
          _isCameraHardwareFlipped = true;
        });
      }
      setState(() {
        _isRecording = true;
        _isVideoPaused = false;
      });

      final cubit = context.read<VerificationCubit>();

      // Stage 1: Look Straight (5s)
      cubit.startStraightStage();
      
      _startTimer(5, () {
        // Stage 2: Turn Left (5s)
        cubit.startLeftStage();
        _startTimer(5, () {
          // Stage 3: Turn Right (5s)
          cubit.startRightStage();
          _startTimer(5, () {
            // Stage 4: Reading Text (5s)
            cubit.startReadingStage(_currentRandomText);
            _startTimer(5, () {
              _stopRecordingAndFinish();
            }, isReadingStage: true);
          }, isValidationStage: true);
        }, isValidationStage: true);
      }, isValidationStage: true);

    } catch (e) {
      debugPrint('Error starting sequence: $e');
    }
  }

  void _startTimer(int seconds, VoidCallback onComplete, {bool isValidationStage = false, bool isReadingStage = false}) {
    _timerSeconds = seconds;
    context.read<VerificationCubit>().updateTimer(_timerSeconds);
    _timer?.cancel();
    _isActionCorrect = true; // Reset action state for new stage

    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      // Only count down if the action is correct (or if it's not a validation stage)
      if (!isValidationStage || _isActionCorrect || isReadingStage) {
        if (_timerSeconds > 1) {
          setState(() {
            _timerSeconds--;
          });
          context.read<VerificationCubit>().updateTimer(_timerSeconds);
          debugPrint('Timer tick: $_timerSeconds s remaining');
        } else {
          _timer?.cancel();
          debugPrint('Stage complete!');
          onComplete();
        }
      } else {
        debugPrint('Timer paused: Waiting for correct action...');
      }
    });
  }

  Future<void> _stopRecordingAndFinish() async {
    try {
      setState(() {
        _isSaving = true;
      });
      final videoFile = await _cameraController!.stopVideoRecording();
      setState(() {
        _isRecording = false;
        _isCameraHardwareFlipped = false;
      });

      // Save to gallery
      await GallerySaver.saveVideo(videoFile.path);
      
      if (mounted) {
        context.read<VerificationCubit>().complete();
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => SuccessScreen(videoPath: videoFile.path),
          ),
        );
      }
    } catch (e) {
      debugPrint('Error stopping recording: $e');
      if (mounted) {
        setState(() {
          _isSaving = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _flutterTts.stop();
    _cameraController?.dispose();
    _faceDetector.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<VerificationCubit, VerificationState>(
      listenWhen: (previous, current) => previous.stage != current.stage,
      listener: (context, state) {
        if (state.stage == VerificationStage.readingText) {
          _speak("Read the text below: ${state.randomText.split('').join(' ')}");
        } else {
          _speak(state.message);
        }
      },
      child: BlocBuilder<VerificationCubit, VerificationState>(
        builder: (context, state) {
          return Scaffold(
            backgroundColor: Colors.black,
            body: Stack(
              children: [
              // Camera Preview
              if (_cameraController != null && _cameraController!.value.isInitialized)
                Center(
                  child: AspectRatio(
                    aspectRatio: 1 / _cameraController!.value.aspectRatio,
                    child: Transform(
                      alignment: Alignment.center,
                      transform: Matrix4.rotationY((Platform.isAndroid && _isCameraHardwareFlipped) ? math.pi : 0),
                      child: RotatedBox(
                        quarterTurns: (Platform.isAndroid && _isCameraHardwareFlipped) ? 3 : 0,
                        child: CameraPreview(_cameraController!),
                      ),
                    ),
                  ),
                ),
              if (_isSaving)
                Container(
                  color: Colors.black54,
                  child: const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(color: Colors.white),
                        SizedBox(height: 16),
                        Text(
                          "Processing Video...",
                          style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                ),

              // Overlay UI
              _buildOverlayUI(state),
            ],
          ),
        );
      },
    ),
  );
}

  Widget _buildStatusMessage(VerificationState state) {
    if (state.stage == VerificationStage.blinkToStart || state.stage == VerificationStage.completed) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(top: 16, left: 20, right: 20),
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        child: _alertMessage.isNotEmpty
            ? Container(
                key: const ValueKey('alert'),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.red.withOpacity(0.8),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.redAccent, width: 2),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.warning_amber_rounded, color: Colors.white),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _alertMessage,
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ),
              )
            : _isActionCorrect 
                ? Container(
                    key: const ValueKey('success'),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.green.withOpacity(0.8),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.greenAccent, width: 2),
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.check_circle_outline, color: Colors.white),
                        SizedBox(width: 10),
                        Text(
                          'Perfect! Hold still',
                          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
      ),
    );
  }

  Widget _buildProgressBar(VerificationState state) {
    final stages = [
      VerificationStage.recordingStraight,
      VerificationStage.recordingLeft,
      VerificationStage.recordingRight,
      VerificationStage.readingText,
    ];

    int currentIndex = stages.indexOf(state.stage);
    if (state.stage == VerificationStage.completed) currentIndex = 4;
    if (currentIndex == -1 && state.stage != VerificationStage.completed) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
      child: Row(
        children: List.generate(4, (index) {
          bool isCompleted = index < currentIndex;
          bool isCurrent = index == currentIndex;

          return Expanded(
            child: Row(
              children: [
                // Step Circle
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: isCompleted || isCurrent ? AppTheme.primaryColor : Colors.grey[800],
                    shape: BoxShape.circle,
                    border: isCurrent ? Border.all(color: Colors.white, width: 2) : null,
                  ),
                  child: Center(
                    child: isCompleted
                        ? const Icon(Icons.check, size: 16, color: Colors.white)
                        : Text(
                            '${index + 1}',
                            style: TextStyle(
                              color: isCurrent ? Colors.white : Colors.grey[400],
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                  ),
                ),
                // Connector Line
                if (index < 3)
                  Expanded(
                    child: Container(
                      height: 2,
                      color: isCompleted ? AppTheme.primaryColor : Colors.grey[800],
                    ),
                  ),
              ],
            ),
          );
        }),
      ),
    );
  }

  Widget _buildOverlayUI(VerificationState state) {
    return Stack(
      children: [
        SafeArea(
          child: Column(
            children: [
              // Progress Bar
              if (state.stage != VerificationStage.blinkToStart && state.stage != VerificationStage.standby)
                _buildProgressBar(state),

              const SizedBox(height: 10),
              // Progress/Status Header
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                margin: const EdgeInsets.symmetric(horizontal: 20),
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      state.stage == VerificationStage.blinkToStart ? Icons.visibility : Icons.fiber_manual_record,
                      color: _isRecording ? Colors.red : Colors.blue,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      state.message,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                    ),
                    if (_isRecording) ...[
                      const SizedBox(width: 12),
                      Text(
                        '${state.secondsRemaining}s',
                        style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold, fontSize: 18),
                      ),
                    ],
                  ],
                ),
              ),
              
              // Alert/Success Message directly under the instruction
              _buildStatusMessage(state),
              
              const Spacer(),

              // Reading Text Section
              if (state.stage == VerificationStage.readingText)
                Container(
                  padding: const EdgeInsets.all(32),
                  margin: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppTheme.primaryColor, width: 2),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'PLEASE READ THIS CLEARLY:',
                        style: TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        state.randomText,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 48,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 8,
                        ),
                      ),
                    ],
                  ),
                ),

              const SizedBox(height: 40),
            ],
          ),
        ),
      ],
    );
  }
}
