/// Separate CI workflow templates per project type.
///
/// These are installed into the *target* repository (`.github/workflows/`)
/// from the app's Menu tab via the GitHub Contents API. They follow the
/// same proven patterns as this repo's own `build-apk.yml`
/// (actions/checkout + subosito/flutter-action + upload-artifact) and
/// contain no secrets — builds only upload artifacts; publishing, if
/// wanted, is added per-repo later.
class WorkflowTemplate {
  const WorkflowTemplate({
    required this.id,
    required this.label,
    required this.fileName,
    required this.description,
    required this.content,
  });

  final String id;
  final String label;
  final String fileName;
  final String description;
  final String content;
}

const androidWorkflowTemplate = WorkflowTemplate(
  id: 'android',
  label: 'Android app',
  fileName: 'build-apk.yml',
  description: 'Flutter APK test build (arm64) + downloadable artifact.',
  content: r'''name: Build APK (test)

on:
  push:
    branches: [main]
    paths-ignore:
      - '**.md'
  workflow_dispatch:

permissions:
  contents: read

jobs:
  apk:
    name: Flutter APK test build
    runs-on: ubuntu-latest
    timeout-minutes: 60
    steps:
      - uses: actions/checkout@v4
      - name: Set up JDK 17
        uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: '17'
      - name: Set up Flutter
        uses: subosito/flutter-action@v2
        with:
          channel: stable
          cache: true
      - name: Install dependencies
        run: flutter pub get
      - name: Test
        run: flutter test
      - name: Build arm64 APK
        run: flutter build apk --release --split-per-abi
      - name: Upload APK
        uses: actions/upload-artifact@v4
        with:
          name: app-arm64-apk
          path: build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
          if-no-files-found: error
          retention-days: 14
''',
);

const webWorkflowTemplate = WorkflowTemplate(
  id: 'web',
  label: 'Web project',
  fileName: 'build-web.yml',
  description: 'Node test + web build (npm/pnpm/yarn auto-detected) + artifact.',
  content: r'''name: Build Web (test)

on:
  push:
    branches: [main]
    paths-ignore:
      - '**.md'
  workflow_dispatch:

permissions:
  contents: read

jobs:
  web:
    name: Web test build
    runs-on: ubuntu-latest
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@v4
      - name: Detect package manager
        id: pm
        run: |
          if [ -f pnpm-lock.yaml ]; then echo "mgr=pnpm" >> "$GITHUB_OUTPUT";
          elif [ -f yarn.lock ]; then echo "mgr=yarn" >> "$GITHUB_OUTPUT";
          else echo "mgr=npm" >> "$GITHUB_OUTPUT"; fi
      - name: Set up Node
        uses: actions/setup-node@v4
        with:
          node-version: '20'
          cache: ${{ steps.pm.outputs.mgr }}
      - name: Install dependencies
        run: |
          case "${{ steps.pm.outputs.mgr }}" in
            pnpm) corepack enable; pnpm install --frozen-lockfile ;;
            yarn) yarn install --frozen-lockfile ;;
            *) npm ci ;;
          esac
      - name: Test (if configured)
        run: |
          case "${{ steps.pm.outputs.mgr }}" in
            pnpm) pnpm test --if-present ;;
            yarn) yarn test --if-present ;;
            *) npm test --if-present ;;
          esac
      - name: Build (if configured)
        run: |
          case "${{ steps.pm.outputs.mgr }}" in
            pnpm) pnpm build --if-present ;;
            yarn) yarn build --if-present ;;
            *) npm run build --if-present ;;
          esac
      - name: Upload web build
        uses: actions/upload-artifact@v4
        with:
          name: web-dist
          path: |
            dist/
            build/
          if-no-files-found: ignore
          retention-days: 14
''',
);

const desktopWorkflowTemplate = WorkflowTemplate(
  id: 'desktop',
  label: 'Desktop project',
  fileName: 'build-desktop.yml',
  description: 'Flutter Linux desktop test build + downloadable bundle.',
  content: r'''name: Build Desktop (test)

on:
  push:
    branches: [main]
    paths-ignore:
      - '**.md'
  workflow_dispatch:

permissions:
  contents: read

jobs:
  linux:
    name: Flutter Linux build
    runs-on: ubuntu-latest
    timeout-minutes: 60
    steps:
      - uses: actions/checkout@v4
      - name: Install Linux dependencies
        run: |
          sudo apt-get update
          sudo apt-get install -y clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev
      - name: Set up Flutter
        uses: subosito/flutter-action@v2
        with:
          channel: stable
          cache: true
      - name: Enable Linux desktop
        run: flutter config --enable-linux-desktop
      - name: Install dependencies
        run: flutter pub get
      - name: Test
        run: flutter test
      - name: Build Linux release
        run: flutter build linux --release
      - name: Upload desktop bundle
        uses: actions/upload-artifact@v4
        with:
          name: linux-bundle
          path: build/linux/x64/release/bundle/
          if-no-files-found: ignore
          retention-days: 14
''',
);

const otherWorkflowTemplate = WorkflowTemplate(
  id: 'other',
  label: 'Other project',
  fileName: 'ci.yml',
  description: 'Generic test/lint CI (Flutter, Node or Python auto-detected).',
  content: r'''name: CI (test)

on:
  push:
    branches: [main]
    paths-ignore:
      - '**.md'
  workflow_dispatch:

permissions:
  contents: read

jobs:
  ci:
    name: Tests
    runs-on: ubuntu-latest
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@v4
      - name: Detect project type
        id: detect
        run: |
          if [ -f pubspec.yaml ]; then echo "kind=flutter" >> "$GITHUB_OUTPUT";
          elif [ -f package.json ]; then echo "kind=node" >> "$GITHUB_OUTPUT";
          elif [ -f pyproject.toml ] || [ -f requirements.txt ] || [ -f pytest.ini ]; then echo "kind=python" >> "$GITHUB_OUTPUT";
          else echo "kind=none" >> "$GITHUB_OUTPUT"; fi
      - name: Flutter test
        if: steps.detect.outputs.kind == 'flutter'
        uses: subosito/flutter-action@v2
        with:
          channel: stable
          cache: true
      - name: Run Flutter tests
        if: steps.detect.outputs.kind == 'flutter'
        run: |
          flutter pub get
          flutter test
      - name: Node tests
        if: steps.detect.outputs.kind == 'node'
        uses: actions/setup-node@v4
        with:
          node-version: '20'
      - name: Run Node tests/build
        if: steps.detect.outputs.kind == 'node'
        run: |
          if [ -f package-lock.json ]; then npm ci;
          elif [ -f pnpm-lock.yaml ]; then corepack enable; pnpm install --frozen-lockfile;
          else npm install; fi
          npm test --if-present
          npm run build --if-present
      - name: Python tests
        if: steps.detect.outputs.kind == 'python'
        uses: actions/setup-python@v5
        with:
          python-version: '3.12'
      - name: Run Python tests
        if: steps.detect.outputs.kind == 'python'
        run: |
          python -m pip install --upgrade pip
          if [ -f requirements.txt ]; then pip install -r requirements.txt; fi
          if python -m pytest --version >/dev/null 2>&1; then python -m pytest -q;
          else echo "No test runner configured yet."; fi
      - name: Nothing to test yet
        if: steps.detect.outputs.kind == 'none'
        run: echo "No recognised project files yet — add tests in this repo."
''',
);

const Map<String, WorkflowTemplate> workflowTemplates = {
  'android': androidWorkflowTemplate,
  'web': webWorkflowTemplate,
  'desktop': desktopWorkflowTemplate,
  'other': otherWorkflowTemplate,
};
