# Contributing to YALA (Yet Another LuCI App)

Thank you for your interest in contributing to YALA! This project is an independent, open-source, GPLv3-licensed mobile client for OpenWrt, originally derived from [`cogwheel0/luci-mobile`](https://github.com/cogwheel0/luci-mobile). I welcome contributions, bug fixes, and feature enhancements that respect open-source licensing and original authorship.

## Table of Contents

- [Code of Conduct](#code-of-conduct)
- [Licensing Requirements](#licensing-requirements)
- [Getting Started](#getting-started)
- [Development Setup](#development-setup)
- [Coding Standards](#coding-standards)
- [Pull Request Process](#pull-request-process)
- [Issue Reporting](#issue-reporting)
- [Feature Requests](#feature-requests)
- [Testing](#testing)
- [Documentation](#documentation)

## Code of Conduct

By participating in this project, you agree to abide by the Code of Conduct. Please be respectful and inclusive in all interactions.

## Licensing Requirements

All contributions to this repository must be licensed under the **GNU General Public License v3.0 (GPL-3.0-or-later)**. By submitting a pull request, you confirm that your contributions comply with GPLv3 and do not incorporate proprietary code or conflicting open-source licenses. Original authorship from `cogwheel0/luci-mobile` is strictly preserved.

## Getting Started

### Prerequisites

- Flutter SDK (version 3.47.1 recommended; 3.32.0 or higher required for Dart `^3.8.1`)
- Dart SDK (version 3.8.1 or higher)
- OpenJDK 21 (17 or higher supported for Android builds)
- Git
- An IDE (VS Code, Android Studio, or IntelliJ IDEA)
- OpenWrt router for testing (optional but recommended)

### Fork and Clone

1. Fork this repository on GitHub (`nightcodex7/yala`).
2. Clone your fork locally:
   ```bash
   git clone https://github.com/YOUR_USERNAME/yala.git
   cd yala
   ```
3. Set the upstream remote to track this main repository:
   ```bash
   git remote add upstream https://github.com/nightcodex7/yala.git
   ```

## Development Setup

### 1. Install Dependencies

```bash
flutter pub get
```

### 2. Run the App

```bash
flutter run
```

### 3. Set Up Your Development Environment

- Install Flutter and Dart extensions in your IDE
- Configure your IDE for Dart/Flutter development
- Set up a code formatter (dart format)

### 4. Testing Environment

For testing with a real router:
- Set up an OpenWrt router with LuCI web interface
- Configure network access to the router
- Note the router's IP address for testing

## Coding Standards

### Dart/Flutter Standards

- Follow the [Dart Style Guide](https://dart.dev/guides/language/effective-dart/style)
- Use `flutter analyze` to check for issues
- Format code using `dart format`
- Follow Flutter best practices and conventions

### Code Organization

- Keep files focused and single-purpose
- Use meaningful file and class names
- Group related functionality together
- Follow the existing project structure

### Naming Conventions

- **Files**: Use snake_case (e.g., `api_service.dart`)
- **Classes**: Use PascalCase (e.g., `NetworkInterface`)
- **Variables**: Use camelCase (e.g., `ipAddress`)
- **Constants**: Use SCREAMING_SNAKE_CASE (e.g., `MAX_RETRY_COUNT`)

### Documentation

- Add comments for complex logic
- Document public APIs and methods
- Update README.md for significant changes
- Include examples for new features

## Pull Request Process

> **Note:** Pull Requests are currently closed and will be enabled soon. In the meantime, please share bug reports or feature suggestions via [GitHub Issues](https://github.com/nightcodex7/yala/issues). The workflow below will apply once PRs are re-enabled.

### 1. Create a Feature Branch

```bash
git checkout -b feature/your-feature-name
```

### 2. Make Your Changes

- Write clean, well-documented code
- Follow the coding standards
- Add tests for new functionality
- Update documentation as needed

### 3. Test Your Changes

```bash
# Run tests
flutter test

# Analyze code (matches CI)
flutter analyze --fatal-warnings --no-fatal-infos

# Format code (matches CI check)
dart format --output=none --set-exit-if-changed .

# Build for different platforms
flutter build apk --release --split-per-abi --flavor community
flutter build ios --no-codesign --release
```

### 4. Commit Your Changes

Use conventional commit messages:

```bash
git commit -m "feat: add new dashboard widget"
git commit -m "fix: resolve authentication timeout issue"
git commit -m "docs: update API documentation"
```

### 5. Push and Create Pull Request

```bash
git push origin feature/your-feature-name
```

Then create a Pull Request on GitHub with:

- **Clear title** describing the change
- **Detailed description** of what was changed and why
- **Screenshots** for UI changes
- **Test instructions** for reviewers
- **Related issues** if applicable

### 6. Pull Request Guidelines

- Keep PRs focused and small
- Respond to review comments promptly
- Update PR based on feedback
- Ensure all CI checks pass

## Issue Reporting

### Before Reporting

1. Check existing issues for duplicates
2. Search the documentation
3. Try to reproduce the issue

### Issue Template

When creating an issue, include:

- **Clear title** describing the problem
- **Detailed description** of the issue
- **Steps to reproduce**
- **Expected vs actual behavior**
- **Environment details** (OS, Flutter version, device)
- **Screenshots** if applicable
- **Logs** if available

### Bug Reports

For bug reports, include:

- Flutter version: `flutter --version`
- Device/emulator details
- Steps to reproduce
- Error messages and stack traces
- Router configuration details

### Feature Requests

For feature requests, include:

- Clear description of the feature
- Use cases and benefits
- Mockups or examples if applicable
- Priority level

## Feature Requests

### Guidelines

- Check if the feature already exists
- Consider the impact on existing functionality
- Think about backward compatibility
- Consider the scope and complexity

### Submitting Feature Requests

1. Use the feature request template
2. Provide clear use cases
3. Include mockups or examples
4. Consider implementation complexity

## Testing

### Unit Tests

- Write tests for new functionality
- Maintain good test coverage
- Use meaningful test names
- Mock external dependencies

### Integration Tests

- Test API communication
- Test authentication flows
- Test error handling
- Test different network conditions

### Manual Testing

- Test on different devices
- Test with different router configurations
- Test error scenarios
- Test performance

### Running Tests

```bash
# Run all tests
flutter test

# Run specific test file
flutter test test/localization_test.dart

# Run with coverage
flutter test --coverage
```

## Documentation

### Code Documentation

- Document public APIs
- Add inline comments for complex logic
- Update method documentation when changing signatures
- Include examples for complex methods

### User Documentation

- Update README.md for new features
- Add usage examples
- Include troubleshooting guides
- Keep screenshots up to date

### API Documentation

- Document API endpoints
- Include request/response examples
- Document error codes
- Keep API documentation current

## Review Process

### Code Review Guidelines

- Be constructive and respectful
- Focus on code quality and functionality
- Consider security implications
- Check for performance issues
- Verify documentation updates

### Review Checklist

- [ ] Code follows style guidelines
- [ ] Tests are included and pass
- [ ] Documentation is updated
- [ ] No security vulnerabilities
- [ ] Performance is acceptable
- [ ] Backward compatibility maintained

## Release Process

### Versioning

This project follows [Semantic Versioning](https://semver.org/):

- **MAJOR**: Breaking changes
- **MINOR**: New features (backward compatible)
- **PATCH**: Bug fixes (backward compatible)

### Release Checklist

- [ ] All tests pass
- [ ] Documentation is updated
- [ ] Changelog is updated
- [ ] Version is bumped
- [ ] Release notes are prepared
- [ ] F-Droid ABI changelogs are synced (`sh scripts/fdroid_changelog.sh --check`)

### F-Droid Per-Release Changelogs

F-Droid builds three per-ABI APKs for every `version: X.Y.Z+N` in `pubspec.yaml` using version codes `N*10+1` (`armeabi-v7a`), `N*10+2` (`arm64-v8a`), and `N*10+3` (`x86_64`), and reads `fastlane/metadata/android/en-US/changelogs/<versionCode>.txt` rather than `<N>.txt`:

1. Write plain-text UTF-8 release notes (no Markdown headings, max **500 bytes**) in `fastlane/metadata/android/en-US/changelogs/<N>.txt`.
2. Generate the ABI-split changelogs and update `default.txt`:
   ```sh
   sh scripts/fdroid_changelog.sh
   ```
   This creates `<N>1.txt`, `<N>2.txt`, and `<N>3.txt`, overwrites `default.txt`, and enforces the 500-byte limit.
3. Commit all updated changelog files before tagging the release. The `Release` workflow runs `sh scripts/fdroid_changelog.sh --check` and fails if any file is missing, oversized, or out of sync.

## Getting Help

### Questions and Support

- Check the documentation first
- Search existing issues
- Ask questions in discussions
- Join the community channels

### Mentorship

New contributors are welcome! I am happy to:

- Help you get started
- Review your first PR
- Provide guidance on complex features
- Answer questions about the codebase

## Recognition

Contributors will be recognized in:

- Project README
- Release notes
- Contributor hall of fame
- GitHub contributors page

Thank you for contributing to YALA! Your contributions help make this project better for everyone. 