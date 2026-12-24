pipeline {
    agent any

    options {
        timestamps()
        disableConcurrentBuilds()
        disableRestartFromStage()
        skipDefaultCheckout()
        timeout(time: 60, unit: 'MINUTES')
    }

    parameters {
        choice(name: 'MODE', choices: ['BUILD_ONLY', 'DEPLOY_EXISTING', 'BUILD_AND_DEPLOY'],
               description: 'Build only, deploy a verified staging image, or build and deploy after the manifest PR is merged.')
        string(name: 'STAGING_TAG', defaultValue: '', description: 'Versioned Harbor tag for DEPLOY_EXISTING.')
        string(name: 'STAGING_DIGEST', defaultValue: '', description: 'Archived Harbor digest for DEPLOY_EXISTING.')
    }

    environment {
        BUILD_REPO = 'https://github.com/Eaglessoft/peppol-reporting-collector-build.git'
        BUILD_BRANCH = 'fm-feature/collector-image'
        UPSTREAM_REPO = 'https://github.com/phax/peppol-reporting-collector.git'
        UPSTREAM_SHA = 'cc41da6569b5a866e540c528bec765bbfea5f0ba'
        MAVEN_IMAGE = 'maven:3.9.16-eclipse-temurin-21'
        CI_POSTGRES_IMAGE = 'postgres:18'
        HARBOR_HOST = 'harbor.eaglessoft.com'
        HARBOR_PROJECT = 'staging.eaglessoft'
        HARBOR_REPO = 'docnaut/peppol-reporting-collector'
        CONFIG_REPO = 'https://dev.azure.com/eaglessoft/EaglesSoft/_git/ES-System'
        CONFIG_BRANCH = 'prod'
        CONFIG_YAML = 'docnaut-staging/phoss-ap/03-peppol-reporting-collector.yaml'
        K8S_CONTEXT = 'local'
        K8S_NAMESPACE = 'docnaut-staging'
        K8S_NAME = 'peppol-reporting-collector'
    }

    stages {
        stage('Check staging manifest branch') {
            when { expression { params.MODE != 'BUILD_ONLY' } }
            steps {
                dir('es-system') {
                    deleteDir()
                    git branch: env.CONFIG_BRANCH, credentialsId: 'azure-devops-credentials', url: env.CONFIG_REPO
                    sh '''#!/bin/bash
set -euo pipefail
git ls-files --error-unmatch "$CONFIG_YAML" >/dev/null
test "$(grep -cE '^kind: ExternalSecret$' "$CONFIG_YAML")" = 1
test "$(grep -cE '^[[:space:]]+image:' "$CONFIG_YAML")" = 1
grep -q 'LOGGING_LEVEL_ROOT' "$CONFIG_YAML"
grep -q 'staging/integration/secret' "$CONFIG_YAML"
'''
                }
            }
        }

        stage('Checkout Collector sources') {
            when { expression { params.MODE != 'DEPLOY_EXISTING' } }
            steps {
                dir('collector-build') {
                    deleteDir()
                    git branch: env.BUILD_BRANCH, url: env.BUILD_REPO
                    sh '''#!/bin/bash
set -euo pipefail
test -r Containerfile
git init upstream
git -C upstream fetch --no-tags --depth=1 "$UPSTREAM_REPO" "$UPSTREAM_SHA"
git -C upstream checkout --detach FETCH_HEAD
test "$(git -C upstream rev-parse HEAD)" = "$UPSTREAM_SHA"
test -r upstream/pom.xml
'''
                }
            }
        }

        stage('Select versioned staging image') {
            steps {
                script {
                    if (params.MODE == 'DEPLOY_EXISTING') {
                        env.IMAGE_TAG = params.STAGING_TAG.trim()
                        env.EXPECTED_DIGEST = params.STAGING_DIGEST.trim()
                    } else {
                        env.BUILD_SHA = sh(returnStdout: true, script: 'git -C collector-build rev-parse HEAD').trim()
                        if (!(env.BUILD_SHA ==~ /[0-9a-f]{40}/)) {
                            error('Invalid Collector build repository revision')
                        }
                        def buildDate = sh(returnStdout: true, script: 'TZ=Europe/Amsterdam date +%Y%m%d').trim()
                        env.IMAGE_TAG = "${buildDate}.${env.BUILD_NUMBER}.${env.BUILD_SHA.take(8)}"
                    }
                    if (!(env.IMAGE_TAG ==~ /[0-9]{8}[.][1-9][0-9]*[.][0-9a-f]{8}/)) {
                        error('Select a version in YYYYMMDD.BUILD.SHA8 format')
                    }
                    if (params.MODE == 'DEPLOY_EXISTING' && !(env.EXPECTED_DIGEST ==~ /sha256:[0-9a-f]{64}/)) {
                        error('DEPLOY_EXISTING requires the exact digest from the staging build')
                    }
                    env.IMAGE_REF = "${env.HARBOR_HOST}/${env.HARBOR_PROJECT}/${env.HARBOR_REPO}:${env.IMAGE_TAG}"
                    env.RELEASE_TAG = "peppol-reporting-collector-${env.IMAGE_TAG}"
                    currentBuild.description = "${params.MODE} ${env.IMAGE_TAG}"
                }
            }
        }

        stage('Build and test on isolated PostgreSQL') {
            when { expression { params.MODE != 'DEPLOY_EXISTING' } }
            steps {
                dir('collector-build') {
                    sh '''#!/bin/bash
set -euo pipefail
unset DOCKER_CONFIG
scope="collector-ci-$(printf '%s' "$BUILD_TAG" | sha256sum | cut -c1-16)"
database="${scope}-postgres"
docker network create "$scope" >/dev/null
cleanup() {
    docker rm -f "$database" >/dev/null 2>&1 || true
    docker network rm "$scope" >/dev/null 2>&1 || true
}
trap cleanup EXIT
docker run -d --name "$database" --network "$scope" --network-alias postgres \
    -e POSTGRES_DB=peppol-collector -e POSTGRES_USER=peppol -e POSTGRES_PASSWORD=peppol \
    "$CI_POSTGRES_IMAGE" >/dev/null
for attempt in $(seq 1 30); do
    if docker exec "$database" pg_isready -h 127.0.0.1 -U peppol -d peppol-collector >/dev/null; then
        break
    fi
    sleep 2
done
docker exec "$database" pg_isready -h 127.0.0.1 -U peppol -d peppol-collector
docker run --rm --network "$scope" --user "$(id -u):$(id -g)" \
    -e HOME=/tmp -e MAVEN_CONFIG=/tmp/maven \
    -e PEPPOL_COLLECTOR_JDBC_URL=jdbc:postgresql://postgres:5432/peppol-collector \
    -e PEPPOL_COLLECTOR_JDBC_USER=peppol -e PEPPOL_COLLECTOR_JDBC_PASSWORD=peppol \
    -v "$PWD:/workspace" -w /workspace/upstream "$MAVEN_IMAGE" \
    mvn -B -ntp -U -Duser.home=/tmp -Dmaven.repo.local=/tmp/maven/repository clean install
cp upstream/peppol-reporting-collector-webapp/target/peppol-reporting-collector-webapp-0.1.0-SNAPSHOT.jar collector.jar
sha256sum collector.jar
'''
                }
            }
            post {
                always {
                    junit testResults: 'collector-build/upstream/**/target/surefire-reports/TEST-*.xml'
                }
            }
        }

        stage('Build and publish immutable Harbor tag') {
            when { expression { params.MODE != 'DEPLOY_EXISTING' } }
            steps {
                dir('collector-build') {
                    sh '''#!/bin/bash
set -euo pipefail
docker build --platform linux/amd64 --pull --file Containerfile \
    --label "org.opencontainers.image.source=$BUILD_REPO" \
    --label "org.opencontainers.image.revision=$UPSTREAM_SHA" \
    --label "org.opencontainers.image.version=$IMAGE_TAG" \
    --label "com.eaglessoft.build.revision=$BUILD_SHA" \
    --tag "$IMAGE_REF" .
'''
                }
                withCredentials([usernamePassword(credentialsId: 'harbor-credentials',
                                                  usernameVariable: 'HARBOR_USER',
                                                  passwordVariable: 'HARBOR_PASSWORD')]) {
                    script {
                        if (harborDigest(true)) {
                            error('The requested Harbor tag already exists')
                        }
                        env.EXPECTED_DIGEST = sh(returnStdout: true, script: '''#!/bin/bash
set -euo pipefail
set +x
export DOCKER_CONFIG="$(mktemp -d)"
trap 'rm -rf "$DOCKER_CONFIG"' EXIT
printf '%s' "$HARBOR_PASSWORD" | docker login --username "$HARBOR_USER" --password-stdin "$HARBOR_HOST" >&2
docker push "$IMAGE_REF" | tee /dev/stderr |
    awk '{ for (i = 1; i < NF; i++) if ($i == "digest:") print $(i+1) }'
''').trim()
                        if (!(env.EXPECTED_DIGEST ==~ /sha256:[0-9a-f]{64}/) ||
                            harborDigest(false) != env.EXPECTED_DIGEST) {
                            error('Harbor tag digest does not match the push result')
                        }
                    }
                }
            }
        }

        stage('Verify and record staging artifact') {
            steps {
                withCredentials([usernamePassword(credentialsId: 'harbor-credentials',
                                                  usernameVariable: 'HARBOR_USER',
                                                  passwordVariable: 'HARBOR_PASSWORD')]) {
                    script {
                        if (harborDigest(false) != env.EXPECTED_DIGEST) {
                            error('The staging Harbor tag no longer identifies the expected image')
                        }
                        env.RUNTIME_DIGESTS = harborRuntimeDigests()
                        writeFile file: 'collector-image.txt',
                                  text: "tag=${env.IMAGE_TAG}\nimage=${env.IMAGE_REF}\ndigest=${env.EXPECTED_DIGEST}\n" +
                                        "runtimeDigests=${env.RUNTIME_DIGESTS}\n" +
                                        (params.MODE == 'DEPLOY_EXISTING' ? '' :
                                            "buildRevision=${env.BUILD_SHA}\nupstreamRevision=${env.UPSTREAM_SHA}\n")
                        archiveArtifacts artifacts: 'collector-image.txt'
                    }
                }
            }
        }

        stage('Publish the ES-System staging manifest') {
            when { expression { params.MODE != 'BUILD_ONLY' } }
            steps {
                dir('es-system') {
                    withCredentials([usernamePassword(credentialsId: 'azure-devops-credentials',
                                                      usernameVariable: 'AZURE_USERNAME',
                                                      passwordVariable: 'AZURE_PAT')]) {
                        sh '''#!/bin/bash
set -euo pipefail
set +x
umask 077
export GIT_ASKPASS="$(mktemp)"
export GIT_TERMINAL_PROMPT=0
trap 'rm -f "$GIT_ASKPASS"' EXIT
cat > "$GIT_ASKPASS" <<'ASKPASS'
#!/bin/sh
case "$1" in
    *sername*) printf '%s\\n' "$AZURE_USERNAME" ;;
    *assword*) printf '%s\\n' "$AZURE_PAT" ;;
    *) exit 1 ;;
esac
ASKPASS
chmod 700 "$GIT_ASKPASS"
test "$(git remote get-url origin)" = "$CONFIG_REPO"
test "$(git -c credential.helper= ls-remote origin "refs/heads/$CONFIG_BRANCH" | cut -f1)" = "$(git rev-parse HEAD)"
remote_tag="$(git -c credential.helper= ls-remote origin "refs/tags/$RELEASE_TAG" "refs/tags/$RELEASE_TAG^{}")"
if [ -n "$remote_tag" ]; then
    tag_commit="$(printf '%s\\n' "$remote_tag" | awk 'index($2, "^{}") { print $1 }')"
    if [ "$tag_commit" = "$(git rev-parse HEAD)" ] &&
       grep -Fxq "          image: $IMAGE_REF" "$CONFIG_YAML"; then
        exit 0
    fi
    echo "The immutable release tag already exists at a different revision" >&2
    exit 1
fi
python3 - "$CONFIG_YAML" "$IMAGE_REF" <<'PY'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
original = path.read_text()
lines = re.findall(r"^([ ]+image:)[ ]+.+$", original, re.M)
if len(lines) != 1:
    raise SystemExit("Expected exactly one Collector image field")
updated = re.sub(r"^([ ]+image:)[ ]+.+$", lambda match: match[1] + " " + sys.argv[2], original, flags=re.M)
path.write_text(updated)
PY
git diff --check
git config user.name 'Jenkins CI'
git config user.email system@eaglessoft.com
if ! git diff --quiet -- "$CONFIG_YAML"; then
    test "$(git diff --name-only)" = "$CONFIG_YAML"
    git add -- "$CONFIG_YAML"
    git commit -m "peppol-reporting-collector (staging): update image to $IMAGE_TAG"
fi
git tag -a "$RELEASE_TAG" -m "Staging image: $IMAGE_REF ($EXPECTED_DIGEST)"
git -c credential.helper= push origin "HEAD:refs/heads/$CONFIG_BRANCH"
test "$(git -c credential.helper= ls-remote origin "refs/heads/$CONFIG_BRANCH" | cut -f1)" = "$(git rev-parse HEAD)"
if ! git -c credential.helper= push origin "refs/tags/$RELEASE_TAG"; then
    echo "The manifest commit was pushed, but the release tag push failed. Stop before rollout." >&2
    exit 1
fi
tag_commit="$(git -c credential.helper= ls-remote origin "refs/tags/$RELEASE_TAG^{}" | cut -f1)"
test "$tag_commit" = "$(git rev-parse HEAD)"
'''
                    }
                }
            }
        }

        stage('Apply and verify the staging rollout') {
            when { expression { params.MODE != 'BUILD_ONLY' } }
            steps {
                withCredentials([usernamePassword(credentialsId: 'harbor-credentials',
                                                  usernameVariable: 'HARBOR_USER',
                                                  passwordVariable: 'HARBOR_PASSWORD')]) {
                    script {
                        if (harborDigest(false) != env.EXPECTED_DIGEST) {
                            error('Harbor digest changed before staging rollout')
                        }
                    }
                }
                withCredentials([file(credentialsId: 'prodkube', variable: 'STAGING_KUBECONFIG')]) {
                    dir('es-system') {
                        sh '''#!/bin/bash
set -euo pipefail
k() {
    kubectl --kubeconfig "$STAGING_KUBECONFIG" --context "$K8S_CONTEXT" --namespace "$K8S_NAMESPACE" "$@"
}
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
awk '/^---[[:space:]]*$/ {exit} {print}' "$CONFIG_YAML" > "$scratch/secret.yaml"
awk 'workload {print; next} /^---[[:space:]]*$/ {workload=1}' "$CONFIG_YAML" > "$scratch/workload.yaml"
test "$(k apply --dry-run=server -o name -f "$scratch/secret.yaml")" = "externalsecret.external-secrets.io/$K8S_NAME"
expected="$(printf '%s\\n' "deployment.apps/$K8S_NAME" "persistentvolumeclaim/$K8S_NAME-data" "service/$K8S_NAME" | sort)"
test "$(k apply --dry-run=server -o name -f "$scratch/workload.yaml" | sort)" = "$expected"
k apply -f "$scratch/secret.yaml"
k wait --for=condition=Ready --timeout=180s "externalsecret/$K8S_NAME"
k apply -f "$scratch/workload.yaml"
k rollout status "deployment/$K8S_NAME" --timeout=420s
observed_image="$(k get "deployment/$K8S_NAME" -o 'jsonpath={.spec.template.spec.containers[?(@.name=="collector")].image}')"
test "$observed_image" = "$IMAGE_REF"
k get pods -l "app.kubernetes.io/name=$K8S_NAME" -o json | python3 -c '
import json, os, sys
expected_image = os.environ["IMAGE_REF"]
expected_digests = set(os.environ["RUNTIME_DIGESTS"].split(","))
pods = json.load(sys.stdin)["items"]
statuses = [status for pod in pods if not pod["metadata"].get("deletionTimestamp")
            for status in pod.get("status", {}).get("containerStatuses", [])
            if status["name"] == "collector" and status.get("ready")]
if len(statuses) != 1 or statuses[0]["image"] != expected_image:
    raise SystemExit("Collector does not have exactly one ready pod on the expected image")
image_id = statuses[0]["imageID"].rsplit("@", 1)[-1].rsplit("://", 1)[-1]
if image_id not in expected_digests:
    raise SystemExit("Collector image ID does not match the verified Harbor image")
print("Ready staging Collector:", expected_image, image_id)
'
'''
                    }
                }
            }
        }
    }
}

def harborRuntimeDigests() {
    sh(returnStdout: true, script: '''#!/bin/bash
set -euo pipefail
set +x
export DOCKER_CONFIG="$(mktemp -d)"
trap 'rm -rf "$DOCKER_CONFIG"' EXIT
printf '%s' "$HARBOR_PASSWORD" | docker login --username "$HARBOR_USER" --password-stdin "$HARBOR_HOST" >&2
python3 - <<'PY'
import json
import os
import re
import subprocess

repo = os.environ["IMAGE_REF"].rsplit(":", 1)[0]
root_digest = os.environ["EXPECTED_DIGEST"]

def manifest(digest):
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest or ""):
        raise SystemExit("Harbor returned an invalid OCI descriptor digest")
    return json.loads(subprocess.check_output(
        ["docker", "buildx", "imagetools", "inspect", "--raw", f"{repo}@{digest}"],
        timeout=30,
    ))

root = manifest(root_digest)
digests = {root_digest}
if "manifests" in root:
    candidates = [entry["digest"] for entry in root["manifests"]
                  if entry.get("platform", {}).get("os") == "linux"
                  and entry.get("platform", {}).get("architecture") == "amd64"]
    if len(candidates) != 1:
        raise SystemExit("Expected one linux/amd64 image in the Harbor index")
    digests.add(candidates[0])
    root = manifest(candidates[0])
config_digest = root.get("config", {}).get("digest")
if not re.fullmatch(r"sha256:[0-9a-f]{64}", config_digest or ""):
    raise SystemExit("Harbor image config digest is missing or invalid")
digests.add(config_digest)
print(",".join(sorted(digests)))
PY
''').trim()
}

def harborDigest(boolean allowMissing) {
    withEnv(["ALLOW_MISSING=${allowMissing}"]) {
        sh(returnStdout: true, script: '''#!/bin/bash
set -euo pipefail
set +x
python3 - <<'PY'
import base64
import json
import os
import re
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import HTTPRedirectHandler, Request, build_opener

class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None

host, project, repo, tag = (os.environ[key] for key in ("HARBOR_HOST", "HARBOR_PROJECT", "HARBOR_REPO", "IMAGE_TAG"))
user, password = os.environ["HARBOR_USER"], os.environ["HARBOR_PASSWORD"]
auth = base64.b64encode(f"{user}:{password}".encode()).decode()
address = f"https://{host}/api/v2.0/projects/{project}/repositories/{quote(quote(repo, safe=''), safe='')}/artifacts/{tag}"
request = Request(address, headers={"Authorization": f"Basic {auth}", "Accept": "application/json"})
try:
    with build_opener(NoRedirect()).open(request, timeout=15) as result:
        artifact = json.load(result)
except HTTPError as error:
    if os.environ["ALLOW_MISSING"] == "true" and error.code == 404:
        errors = json.loads(error.read()).get("errors", [])
        if errors and all(entry.get("code") == "NOT_FOUND" for entry in errors):
            raise SystemExit(0)
    raise SystemExit(f"Harbor artifact query failed: HTTP {error.code}")
except (URLError, TimeoutError, ValueError):
    raise SystemExit("Harbor artifact response was unavailable or invalid")

digest = artifact.get("digest")
if not re.fullmatch(r"sha256:[0-9a-f]{64}", digest or ""):
    raise SystemExit("Harbor returned an invalid image digest")
print(digest)
PY
''').trim()
    }
}
