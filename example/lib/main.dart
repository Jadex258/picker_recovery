import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:picker_recovery/picker_recovery.dart';

import 'src/app.dart';
import 'src/gateway.dart';
import 'src/host_store.dart';
import 'src/receipt_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final Directory support = await getApplicationSupportDirectory();
  final PickerRecovery owner = PickerRecovery();
  final ReceiptController controller = ReceiptController(
    gateway: PluginPickerRecoveryGateway(owner),
    hostStore: HostStore(
      Directory('${support.path}${Platform.pathSeparator}receipt_example'),
    ),
  );
  runApp(ReceiptApp(controller: controller));
}
