import 'dart:io' show File;

import 'package:flutter/widgets.dart' show BuildContext;
import 'package:pochi/pochi.dart' as pochi;

/// On the web the Wallet Diary reads receipts itself (web/ocr.js).
pochi.ReceiptReader? alutaReceiptReader() => null;

bool canReadAsReceipts(List<String> paths) => false;

bool offerSharedReceipts(List<String> paths) => false;

bool get receiptReaderAvailable => false;

void forgetSharedReceipts() {}

Future<String?> readMoneyText(String path) async => null;

BuildContext? Function()? _pickerContext;

/// Where Aluta's camera is shown for a receipt photo (Home).
void setReceiptPickerContext(BuildContext? Function()? find) => _pickerContext = find;

BuildContext? receiptPickerContext() => _pickerContext?.call();

Future<File?> chooseOneReceipt({bool camera = false}) async => null;

bool get receiptCameraAvailable => false;
