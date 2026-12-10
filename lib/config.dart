/// Demo configuration. Override at build time with
/// `--dart-define=ORDER_ID=...` etc. No secrets live here.
abstract final class DemoConfig {
  static const String baseUrl = String.fromEnvironment(
    'BASE_URL',
    defaultValue: 'https://gps-tracking-9edc.onrender.com',
  );
  static const String orderId = String.fromEnvironment(
    'ORDER_ID',
    defaultValue: '846287r2tugjw32u4527425462424',
  );
  static const String customerId = String.fromEnvironment(
    'CUSTOMER_ID',
    defaultValue: 'CUST_1',
  );
}
