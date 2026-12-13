import 'package:flutter/material.dart';
import 'driver_theme.dart';

class DriverLanguage extends InheritedNotifier<ValueNotifier<String>> {
  DriverLanguage({super.key, required super.child})
    : super(notifier: DriverThemeController.language);
}

extension DriverStrings on BuildContext {
  String tr(String source) {
    final language =
        dependOnInheritedWidgetOfExactType<DriverLanguage>()?.notifier?.value;
    return language == 'hi' ? _hindi[source] ?? source : source;
  }
}

const _hindi = <String, String>{
  "Home": "होम",
  "My Rides": "मेरी यात्राएँ",
  "My rides": "मेरी यात्राएँ",
  "Earnings": "कमाई",
  "Profile": "प्रोफ़ाइल",
  "Documents": "दस्तावेज़",
  "My Details": "मेरी जानकारी",
  "Notifications": "सूचनाएँ",
  "Settings": "सेटिंग्स",
  "About Alvzyo Driver": "Alvzyo Driver के बारे में",
  "App Updates": "ऐप अपडेट",
  "Share App": "ऐप साझा करें",
  "Help and support": "सहायता",
  "Privacy policy": "गोपनीयता नीति",
  "Terms and conditions": "नियम और शर्तें",
  "Permissions": "अनुमतियाँ",
  "Language": "भाषा",
  "App preferences": "ऐप की प्राथमिकताएँ",
  "App theme": "ऐप की थीम",
  "Location and GPS": "लोकेशन और जीपीएस",
  "Open device app settings": "फ़ोन की ऐप सेटिंग्स खोलें",
  "Information": "जानकारी",
  "Push notifications": "पुश सूचनाएँ",
  "Go online": "ऑनलाइन जाएँ",
  "Go offline": "ऑफ़लाइन जाएँ",
  "You are online": "आप ऑनलाइन हैं",
  "You are offline": "आप ऑफ़लाइन हैं",
  "Start trip": "यात्रा शुरू करें",
  "Complete trip": "यात्रा पूरी करें",
  "I have arrived": "मैं पहुँच गया हूँ",
  "I am on the way": "मैं रास्ते में हूँ",
  "Accept": "स्वीकार करें",
  "Go live & accept": "ऑनलाइन जाकर स्वीकार करें",
  "Reject": "अस्वीकार करें",
  "Cancel ride": "यात्रा रद्द करें",
  "Navigate to pickup": "पिकअप तक जाएँ",
  "Navigate to destination": "गंतव्य तक जाएँ",
  "Call customer": "ग्राहक को कॉल करें",
  "Return to ride controls": "यात्रा पर वापस जाएँ",
  "Recent rides": "हाल की यात्राएँ",
  "Ride details": "यात्रा की जानकारी",
  "Logout": "लॉग आउट",
  "Sign out": "साइन आउट",
  "Enable": "चालू करें",
  "Account": "खाता",
  "Status": "स्थिति",
  "Vehicle": "वाहन",
  "Pickup": "पिकअप",
  "Destination": "गंतव्य",
  "Final fare": "अंतिम किराया",
  "Duration": "अवधि",
  "Distance": "दूरी",
  "Quoted fare": "अनुमानित किराया",
  "Payment": "भुगतान",
  "Review your recent and active driver trips.":
      "अपनी हाल की और चालू यात्राएँ देखें।",
  "Emergency · Call 112": "आपातकाल · 112 पर कॉल करें",
};
