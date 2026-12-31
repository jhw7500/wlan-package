# 자체 실행기와 비공개 전환 순서

저장소가 비공개이면 GitHub 제공 실행기의 시간을 계정의 다른 비공개 저장소와 나눠 쓰고, 그 시간이
떨어지면 작업이 시작되지 않는다. 그래서 비공개일 때는 이 저장소의 검사를 이 폴더의 실행기로 보낸다.
공개일 때는 외부 PR의 코드가 서버에서 돌 수 있으므로 쓰지 않는다.

## 어디서 도는가

| 작업 | 공개 | 비공개 |
|---|---|---|
| Source Gate, Build and Test, ShellCheck | `ubuntu-24.04` | 저장소 변수 `CI_RUNNER`가 가리키는 이 실행기 |
| Claude 리뷰와 대화, 커밋 증거 점검 | `ubuntu-latest` | 저장소 변수 `REVIEW_RUNNER`가 가리키는 [공용 리뷰 실행기](https://github.com/jhw7500/automation/blob/main/docs/workflows/contracts.md#review-audit-and-chat-runner-v199-chat-from-v1100) |
| Gemini와 OpenCode의 자동 리뷰, OpenCode 댓글 명령 | `ubuntu-latest` | 끈다. `workflow-config.yml`에서 꺼 둔 리뷰어도 시작할 때마다 GitHub 실행기를 쓴다 |
| Gemini 댓글 명령(`gemini-dispatch.yml`) | 2026-12-30에 GitHub에서 껐다 | 꺼 둔 대로 둔다. 켜면 PR, 이슈, 댓글이 생길 때마다 GitHub 실행기를 쓴다 |
| 손으로 부르는 Gemini 이슈 분류 | `ubuntu-latest` | `ubuntu-latest`. 이것만 계정의 시간을 쓴다 |

비공개인데 변수가 없으면 GitHub 제공 실행기를 쓴다.

검사와 끄기로 한 워크플로를 GitHub에 두면 월 약 5,900분이 든다. 2026-12-23~30의 7.1일에 돈 Source Gate 79회
(830분), Build and Test 77회와 ShellCheck 47회(작업 2개씩), 끄기로 한 워크플로의 작업 약 326개를 작업당 1분
올림으로 센 추정이다.

실행기는 한 번에 작업 하나를 새 컨테이너에서 돌린다. Source Gate는 약 10분 걸리고 그동안 다른 검사는
기다린다. 리뷰는 다른 실행기라 기다리지 않는다. 실행기가 꺼져 있으면 작업은 실패하지 않고 기다리며,
GitHub가 24시간 뒤에 끝낸다.

## 파일

- `Dockerfile`: 세 워크플로가 설치하는 패키지가 들어 있다. 컨테이너는 `sudo`를 거부하므로 워크플로의
  설치 단계는 GitHub 실행기에서만 돈다. 시험에 새 도구가 필요하면 워크플로와 여기에 함께 더하고 이미지를
  다시 만든다. GitHub 이미지에 이미 있는 도구도 적는다. 이 이미지에는 없다.
- `run-once.sh`, `require-private.sh`, `wlan-package-ci.service`:
  [공용 실행기](https://github.com/jhw7500/automation/tree/df07c9c8e58f481e9009ca5e0a2ac760fb325745/.github/runner)에서
  가져와 이름과 이미지를 바꿨다. 등록하기 전과 작업을 시작하기 전에 저장소가 비공개인지 확인한다.
- `seccomp.json`: [Docker 28.1.1의 기본 프로필](https://github.com/moby/moby/blob/v28.1.1/profiles/seccomp/default.json)에
  규칙 하나를 더했다. #297 시험이 쓰는 `unshare -Upf`(새 사용자·PID 네임스페이스)만 허용한다. 이 규칙이
  없으면 그 시험 두 개가 스킵으로 세지도 않은 채 빠진다. 대신 사용자 네임스페이스가 있어야 되는 커널 결함을
  이 컨테이너의 작업이 쓸 수 있게 된다. 그래서 서버 커널의 보안 갱신을 미루지 않는다.

## 비공개로 바꾸는 순서

1. 서버에서 이미지를 만들고 설치한다. 공개 저장소이면 실행기가 등록을 거부하므로 서비스는 아직 켜지 않는다.

   ```sh
   cd .github/runner
   docker build -t wlan-package-ci .
   install -Dm755 run-once.sh ~/.local/share/wlan-package-ci/run-once.sh
   install -Dm644 seccomp.json ~/.local/share/wlan-package-ci/seccomp.json
   install -Dm644 wlan-package-ci.service ~/.config/systemd/user/wlan-package-ci.service
   systemctl --user daemon-reload
   ```

2. 작업을 보낼 실행기를 정하고, 쓰지 않는 리뷰어의 워크플로를 끈다. 변수는 저장소가 비공개일 때만 쓰이므로
   공개인 동안 검사는 그대로 GitHub 실행기에서 돈다.

   ```sh
   gh variable set CI_RUNNER --repo jhw7500/wlan-package --body wlan-package-ci
   gh variable set REVIEW_RUNNER --repo jhw7500/wlan-package --body review-runner-wlan-package
   for workflow in gemini-auto-review.yml opencode-auto-review.yml opencode.yml; do
     gh workflow disable "$workflow" --repo jhw7500/wlan-package
   done
   gh api repos/jhw7500/wlan-package/actions/workflows --jq '.workflows[] | select(.state != "active") | .path'
   ```

   마지막 명령에 위 세 파일과 `gemini-dispatch.yml`이 나와야 한다. 빠진 것이 있으면 같은 방법으로 끈다.

3. 끝나지 않은 run이 없는지 보고 저장소를 비공개로 바꾼다. 아래 명령이 아무것도 출력하지 않으면 없는 것이다.

   ```sh
   gh run list --repo jhw7500/wlan-package --limit 100 --json workflowName,status,url --jq '.[] | select(.status != "completed")'
   ```

   공개일 때 시작한 run은 이벤트에 공개로 적혀 있어, 비공개로 바꾼 뒤에 남은 작업이 시작되거나 다시 실행해도
   GitHub 실행기로 가고 계정의 시간을 쓴다. 바꾼 뒤에 새로 시작한 run은 다음 단계에서 실행기가 켜질 때까지
   기다린다. 그래서 자동으로 도는 작업에는 계정의 남은 실행 시간이 필요하지 않다.
4. 두 실행기를 켠다. 리뷰 실행기의 파일은 서버에 이미 설치돼 있어야 한다.

   ```sh
   systemctl --user enable --now wlan-package-ci review-runner@wlan-package
   gh api repos/jhw7500/wlan-package/actions/runners --jq '.runners[] | [.name, .status, .busy] | @tsv'
   ```

   두 번째 명령에 `wlan-package-ci-…`와 `review-runner-wlan-package-…`가 `online`으로 나와야 한다.
5. PR 한 건에서 Source Gate, Build and Test, ShellCheck, Claude 리뷰, 커밋 증거 점검이 모두 시작해 끝나는지
   확인한다. 커밋 증거 점검은 시작하지 못해도 run이 `success`로 보이므로 작업 자체를 본다.

## 공개로 되돌리는 순서

실행기를 먼저 끈다. 작업 전 확인은 이벤트에 적힌 값을 보므로, 비공개일 때 생긴 이벤트는 그 뒤에도 통과한다.

1. 새 작업을 GitHub 실행기로 보낸다.

   ```sh
   gh variable delete CI_RUNNER --repo jhw7500/wlan-package
   gh variable delete REVIEW_RUNNER --repo jhw7500/wlan-package
   ```

2. 이미 실행기를 기다리던 작업은 계속 그 실행기를 기다린다. 끝나기를 기다리거나 취소한다.
3. 실행기를 끄고, 목록이 비었는지 확인한다.

   ```sh
   systemctl --user disable --now wlan-package-ci review-runner@wlan-package
   gh api repos/jhw7500/wlan-package/actions/runners --jq .total_count
   ```

4. `0`이 나온 뒤에 저장소를 공개로 바꾼다.
5. 비공개로 바꿀 때 끈 워크플로를 다시 켠다. 공개로 바꿔도 저절로 켜지지 않는다. `gemini-dispatch.yml`은 다른 이유로
   먼저 껐으므로 여기서 켜지 않는다.

   ```sh
   for workflow in gemini-auto-review.yml opencode-auto-review.yml opencode.yml; do
     gh workflow enable "$workflow" --repo jhw7500/wlan-package
   done
   ```

## 실행기를 고친 뒤

바뀐 파일의 설치 명령을 다시 실행한다. 이미 기다리는 실행기는 옛 판으로 작업 하나를 더 받는다. 바로 바꾸려면
위 목록에서 `busy`가 `false`인지 보고 `systemctl --user restart wlan-package-ci`를 실행한다.

서버를 다시 켠 뒤 실행기가 등록되지 않으면 `journalctl --user -u wlan-package-ci`를 본다. 키링이 잠긴 것이면
터미널에서 `jhw-control-host unlock`을 실행한다.
