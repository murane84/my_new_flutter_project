import 'package:flutter/widgets.dart' show BuildContext;
import 'package:pochi/pochi.dart' as pochi;

/// On the web the Wallet Diary reads receipts itself (web/ocr.js).
pochi.ReceiptReader? alutaReceiptReader() => null;

bool canReadAsReceipts(List<String> paths) => false;

bool offerSharedReceipts(List<String> paths) => false;

bool get receiptReaderAvailable => false;

Future<String?> readMoneyText(String path) async => null;

void setReceiptPickerContext(BuildContext? Function()? find) {}
