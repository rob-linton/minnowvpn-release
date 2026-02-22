/// Input validation utilities following NIST SP 800-63B guidelines

/// Minimum password length per NIST guidelines
const int minPasswordLength = 8;

/// Maximum password length to prevent DoS via bcrypt
const int maxPasswordLength = 128;

/// Validates email format
/// Returns true if the email has a valid format
bool isValidEmail(String email) {
  if (email.isEmpty || email.length > 254) return false;
  return RegExp(r'^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$')
      .hasMatch(email);
}

/// Validates password strength following NIST SP 800-63B guidelines
/// NIST recommends length-based validation over composition rules
/// Returns null if valid, or an error message if invalid
String? validatePassword(String password) {
  if (password.length < minPasswordLength) {
    return 'Password must be at least $minPasswordLength characters';
  }
  if (password.length > maxPasswordLength) {
    return 'Password must not exceed $maxPasswordLength characters';
  }
  // NIST recommends against composition rules (uppercase, numbers, symbols)
  // Length and breach checking are more effective
  return null;
}

/// Checks if password meets minimum requirements
bool isStrongPassword(String password) {
  return validatePassword(password) == null;
}

/// Validates a client name
String? validateClientName(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) {
    return 'Client name is required';
  }
  if (trimmed.length > 100) {
    return 'Client name must not exceed 100 characters';
  }
  return null;
}

/// Validates an enrollment code format
/// Expected format: XXXX-XXXX or XXXXXXXX (8 alphanumeric chars)
bool isValidEnrollmentCode(String code) {
  final normalized = code.toUpperCase().replaceAll('-', '');
  if (normalized.length != 8) return false;
  return RegExp(r'^[A-Z0-9]{8}$').hasMatch(normalized);
}

/// Sanitize a string for safe logging (remove sensitive data patterns)
String sanitizeForLog(String input) {
  // Mask JWT tokens
  var sanitized = input.replaceAllMapped(
    RegExp(r'eyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+'),
    (match) => '[JWT_TOKEN]',
  );
  // Mask API keys
  sanitized = sanitized.replaceAllMapped(
    RegExp(r'(minnowvpn_|sg_live_)[A-Za-z0-9]{32}'),
    (match) => '[API_KEY]',
  );
  return sanitized;
}
