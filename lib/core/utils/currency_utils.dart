/// Maps ISO 3166-1 alpha-2 country codes to their primary currency.
///
/// Used to infer the currency for a trip from the start location's country,
/// and to format prices throughout the app.
library;

class CurrencyInfo {
  const CurrencyInfo({
    required this.code,
    required this.symbol,
    this.symbolBeforeAmount = true,
    this.decimalDigits = 0,
    this.thousandsSeparator = ',',
  });

  /// ISO 4217 currency code (e.g. "INR", "USD").
  final String code;

  /// Display symbol (e.g. "₹", "$"). Falls back to [code] in formatting if a
  /// font lacks the glyph.
  final String symbol;

  /// Most currencies place the symbol before the amount. Notable exceptions:
  /// most European countries write "100 €", Nordic countries write "100 kr".
  final bool symbolBeforeAmount;

  /// Default decimal precision for display. Travel-app prices are usually
  /// whole numbers, so we default to 0 for cleaner display.
  final int decimalDigits;

  final String thousandsSeparator;
}

/// Catalog of supported currencies. Indexed by ISO 4217 code.
const _currencies = <String, CurrencyInfo>{
  'INR': CurrencyInfo(code: 'INR', symbol: '₹'),
  'USD': CurrencyInfo(code: 'USD', symbol: '\$'),
  'EUR': CurrencyInfo(code: 'EUR', symbol: '€', symbolBeforeAmount: false),
  'GBP': CurrencyInfo(code: 'GBP', symbol: '£'),
  'JPY': CurrencyInfo(code: 'JPY', symbol: '¥'),
  'CNY': CurrencyInfo(code: 'CNY', symbol: '¥'),
  'AUD': CurrencyInfo(code: 'AUD', symbol: 'A\$'),
  'CAD': CurrencyInfo(code: 'CAD', symbol: 'C\$'),
  'SGD': CurrencyInfo(code: 'SGD', symbol: 'S\$'),
  'AED': CurrencyInfo(code: 'AED', symbol: 'AED '),
  'THB': CurrencyInfo(code: 'THB', symbol: '฿'),
  'IDR': CurrencyInfo(code: 'IDR', symbol: 'Rp'),
  'MYR': CurrencyInfo(code: 'MYR', symbol: 'RM'),
  'PHP': CurrencyInfo(code: 'PHP', symbol: '₱'),
  'VND': CurrencyInfo(code: 'VND', symbol: '₫', symbolBeforeAmount: false),
  'LKR': CurrencyInfo(code: 'LKR', symbol: 'Rs '),
  'NPR': CurrencyInfo(code: 'NPR', symbol: 'Rs '),
  'BDT': CurrencyInfo(code: 'BDT', symbol: '৳'),
  'PKR': CurrencyInfo(code: 'PKR', symbol: 'Rs '),
  'CHF': CurrencyInfo(code: 'CHF', symbol: 'CHF '),
  'SEK': CurrencyInfo(code: 'SEK', symbol: 'kr', symbolBeforeAmount: false),
  'NOK': CurrencyInfo(code: 'NOK', symbol: 'kr', symbolBeforeAmount: false),
  'DKK': CurrencyInfo(code: 'DKK', symbol: 'kr', symbolBeforeAmount: false),
  'NZD': CurrencyInfo(code: 'NZD', symbol: 'NZ\$'),
  'ZAR': CurrencyInfo(code: 'ZAR', symbol: 'R'),
  'BRL': CurrencyInfo(code: 'BRL', symbol: 'R\$'),
  'MXN': CurrencyInfo(code: 'MXN', symbol: 'Mex\$'),
  'TRY': CurrencyInfo(code: 'TRY', symbol: '₺'),
  'KRW': CurrencyInfo(code: 'KRW', symbol: '₩'),
  'HKD': CurrencyInfo(code: 'HKD', symbol: 'HK\$'),
  'TWD': CurrencyInfo(code: 'TWD', symbol: 'NT\$'),
  'EGP': CurrencyInfo(code: 'EGP', symbol: 'E£'),
  'SAR': CurrencyInfo(code: 'SAR', symbol: 'SAR '),
  'RUB': CurrencyInfo(code: 'RUB', symbol: '₽'),
};

/// Country (ISO 3166-1 alpha-2) → currency code mapping.
///
/// Covers the most common road-trip / tourist destinations. Countries that
/// share the Euro are mapped explicitly so the lookup stays a single
/// dictionary access. Unknown countries fall back to USD downstream.
const _countryToCurrency = <String, String>{
  'IN': 'INR',
  'US': 'USD',
  'GB': 'GBP',
  'JP': 'JPY',
  'CN': 'CNY',
  'AU': 'AUD',
  'CA': 'CAD',
  'SG': 'SGD',
  'AE': 'AED',
  'TH': 'THB',
  'ID': 'IDR',
  'MY': 'MYR',
  'PH': 'PHP',
  'VN': 'VND',
  'LK': 'LKR',
  'NP': 'NPR',
  'BD': 'BDT',
  'PK': 'PKR',
  'CH': 'CHF',
  'SE': 'SEK',
  'NO': 'NOK',
  'DK': 'DKK',
  'NZ': 'NZD',
  'ZA': 'ZAR',
  'BR': 'BRL',
  'MX': 'MXN',
  'TR': 'TRY',
  'KR': 'KRW',
  'HK': 'HKD',
  'TW': 'TWD',
  'EG': 'EGP',
  'SA': 'SAR',
  'RU': 'RUB',
  // Eurozone
  'DE': 'EUR', 'FR': 'EUR', 'IT': 'EUR', 'ES': 'EUR', 'NL': 'EUR',
  'BE': 'EUR', 'AT': 'EUR', 'PT': 'EUR', 'IE': 'EUR', 'FI': 'EUR',
  'GR': 'EUR', 'LU': 'EUR', 'SK': 'EUR', 'SI': 'EUR', 'EE': 'EUR',
  'LV': 'EUR', 'LT': 'EUR', 'MT': 'EUR', 'CY': 'EUR', 'HR': 'EUR',
};

/// Returns the [CurrencyInfo] for an ISO 4217 [code]. Falls back to USD when
/// the code is unknown.
CurrencyInfo currencyFor(String? code) {
  if (code == null) return _currencies['USD']!;
  return _currencies[code.toUpperCase()] ?? _currencies['USD']!;
}

/// Returns the currency code for an ISO 3166-1 alpha-2 [countryCode].
/// Returns null when the country isn't in our catalog (caller decides the
/// fallback — usually the profile currency).
String? currencyForCountry(String? countryCode) {
  if (countryCode == null) return null;
  return _countryToCurrency[countryCode.toUpperCase()];
}

/// Formats [amount] using the place's [currencyCode]. When [profileCurrencyCode]
/// is provided and differs, appends the ISO code in brackets so users can
/// tell foreign-currency prices apart from their home currency — e.g.
/// `"$50 (USD)"` when the user's profile is INR.
String formatPrice(
  num amount, {
  required String currencyCode,
  String? profileCurrencyCode,
  int? decimalDigits,
}) {
  final info = currencyFor(currencyCode);
  final digits = decimalDigits ?? info.decimalDigits;
  final formatted = _formatNumber(amount, info, digits);

  final body = info.symbolBeforeAmount
      ? '${info.symbol}$formatted'
      : '$formatted ${info.symbol.trim()}';

  final profile = profileCurrencyCode?.toUpperCase();
  final actual = info.code.toUpperCase();
  if (profile != null && profile != actual) {
    return '$body ($actual)';
  }
  return body;
}

/// Just the symbol for use in icons / standalone places (e.g. budget tracker
/// where the amount is rendered separately).
String currencySymbol(String? code) => currencyFor(code).symbol.trim();

String _formatNumber(num amount, CurrencyInfo info, int digits) {
  final negative = amount < 0;
  final abs = amount.abs().toDouble();
  final fixed = abs.toStringAsFixed(digits);
  final parts = fixed.split('.');
  final intPart = parts[0];
  final decPart = parts.length > 1 ? parts[1] : '';

  // Indian numbering uses 2-digit grouping after the first 3 digits
  // (lakh / crore). Other currencies use standard 3-digit grouping.
  final grouped = info.code == 'INR'
      ? _groupIndian(intPart, info.thousandsSeparator)
      : _groupThousands(intPart, info.thousandsSeparator);

  final body = decPart.isEmpty ? grouped : '$grouped.$decPart';
  return negative ? '-$body' : body;
}

String _groupThousands(String digits, String sep) {
  if (digits.length <= 3) return digits;
  final buf = StringBuffer();
  final firstChunk = digits.length % 3;
  if (firstChunk > 0) {
    buf.write(digits.substring(0, firstChunk));
    if (digits.length > firstChunk) buf.write(sep);
  }
  for (var i = firstChunk; i < digits.length; i += 3) {
    buf.write(digits.substring(i, i + 3));
    if (i + 3 < digits.length) buf.write(sep);
  }
  return buf.toString();
}

String _groupIndian(String digits, String sep) {
  if (digits.length <= 3) return digits;
  final lastThree = digits.substring(digits.length - 3);
  final rest = digits.substring(0, digits.length - 3);
  final buf = StringBuffer();
  // Group remaining digits in pairs from the right.
  final firstChunk = rest.length % 2;
  if (firstChunk > 0) {
    buf.write(rest.substring(0, firstChunk));
    if (rest.length > firstChunk) buf.write(sep);
  }
  for (var i = firstChunk; i < rest.length; i += 2) {
    buf.write(rest.substring(i, i + 2));
    if (i + 2 < rest.length) buf.write(sep);
  }
  buf.write(sep);
  buf.write(lastThree);
  return buf.toString();
}
