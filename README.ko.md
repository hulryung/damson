[English](README.md) · [홈페이지](https://damson.app/ko) · [최신 버전 다운로드](https://github.com/hulryung/damson/releases/latest)

# Damson — 한글로 일하는 개발자를 위한 맥 터미널

“한글로 설명해 줘”를 쓰려는데 첫 글자부터 `ㅎ한글`이 된다면?

Damson은 앱을 켜자마자 한글을 입력할 때 첫 자음이 따로 찍히는 문제를 추적했습니다. 첫 키를 누르기 전에 macOS 입력기를 미리 준비하고, 조합 중인 글자는 커서 자리에 표시합니다. [원인을 찾은 과정과 구현 기록](docs/KOREAN-IME.md)도 공개했습니다.

[![Damson에서 한글을 입력하고 화면을 나눠 작업하는 모습](assets/damson-promo-ko.gif)](assets/damson-promo-ko.mp4)

[4.8초 영상 보기](assets/damson-promo-ko.mp4) · [실제 분할 화면 크게 보기](assets/screenshots/split-workspace.png)

## 설치

macOS 13 Ventura 이상에서 사용할 수 있는 [MIT 라이선스](LICENSE)의 오픈 소스 베타입니다. [최신 릴리스](https://github.com/hulryung/damson/releases/latest)에서 DMG를 열고 Damson을 응용 프로그램 폴더로 옮기세요. Homebrew를 쓴다면 아래 한 줄로 설치할 수 있습니다.

```sh
brew install --cask hulryung/tap/damson
```

## 다음 작업에서 써 보세요

**긴 답변을 읽을 때** ⌃⌘T를 눌러 보세요. 문장은 글자마다 폭이 다른 글꼴로 읽고, 표의 테두리와 열 시작 위치는 그대로 유지할 수 있습니다. 트랙패드로 긴 로그를 훑을 때는 픽셀 단위로 스크롤됩니다.

**Claude Code를 여러 탭에서 돌릴 때** 어느 탭이 내 답을 기다리는지 일일이 찾아다닐 필요가 없습니다. **Tools → Agent Activity**에서 응답을 기다리는 작업을 맨 위에 보여줍니다. 항목을 선택하고 Return을 누르면 해당 화면으로 이동합니다. Claude Code와 Codex 연동은 **Settings → Agents → Setup**에서 시작하세요.

**에이전트가 쓴 Markdown 문서를 읽을 때** 출력에 나온 `.md` 경로를 ⌘-클릭하면 기본 앱으로 열립니다. 같은 개발자가 만든 무료 오픈 소스 앱 [Markdown Prism](https://github.com/hulryung/markdown-prism)을 쓰면 표, 수식, 다이어그램까지 보기 좋게 읽을 수 있고, 파일이 바뀌면 화면도 새로 고쳐집니다. [함께 쓰는 방법](https://damson.app/ko/markdown-prism)

**내일도 같은 프로젝트를 열 때** 서버, 테스트, 코드 리뷰용으로 나눈 화면을 **Tools**에서 작업 공간 프리셋으로 저장하세요. 다시 열면 폴더와 탭 이름, 분할 배치가 돌아오고 각 셸은 새로 시작합니다.

[작업 공간 기능 안내](docs/WORKBENCH.md) · [영문 전체 설명과 빌드 방법](README.md)

한글을 입력하다 글자가 어긋났다면 [GitHub 이슈](https://github.com/hulryung/damson/issues)에 macOS 버전, 사용한 입력기, 누른 키 순서와 실제로 찍힌 글자를 알려주세요.
