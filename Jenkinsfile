/*
 * Jhanvi Cars — Jenkins CI   (CD is Spinnaker → EKS, see docs/jenkins-spinnaker.md)
 *
 * Multibranch Pipeline job "jhanvi-cars":
 *
 *   pull request  -> plan, test, build images of changed services (no push)
 *   main          -> plan, test, build + push changed images to Docker Hub,
 *                    commit the new tags to helm/jhanvi-cars/values.yaml ("[skip ci]"),
 *                    push an annotated git tag release-<build>,
 *                    archive deploy.properties  ──► Spinnaker's Jenkins trigger
 *
 * "Changed" means changed since the last release tag, so nothing is missed if a
 * build fails. Builds with nothing to deploy end as NOT_BUILT, which does not
 * trigger Spinnaker.
 *
 * Agent (label "docker"): git, docker (BuildKit), python3.
 * Plugins: Pipeline, Git, GitHub Branch Source, Docker Pipeline, Pipeline Utility Steps,
 *          Credentials Binding, Timestamper.
 * Credentials:
 *   dockerhub-creds  Username + password  Docker Hub user + access token (Read & Write)
 *   github-push      Username + password  GitHub user + fine-grained PAT (Contents: read & write)
 *   frontend-env     Secret file          frontend/.env.local (VITE_GOOGLE_MAPS_API_KEY=...)
 */

// Script-level (binding) variables, shared by all stages
plan = [services: [], chartChanged: false, deploy: false]
skip = false

pipeline {
    agent { label 'docker' }

    options {
        timestamps()
        disableConcurrentBuilds()
        buildDiscarder(logRotator(numToKeepStr: '30', artifactNumToKeepStr: '30'))
        timeout(time: 60, unit: 'MINUTES')
    }

    parameters {
        choice(name: 'SERVICES', choices: ['changed', 'all'],
               description: 'changed = services changed since the last release; all = rebuild everything')
        booleanParam(name: 'RUN_TESTS', defaultValue: true, description: 'Run type-check and unit tests')
    }

    environment {
        DOCKERHUB_NAMESPACE = 'jhanviadmin'
        VALUES_FILE         = 'helm/jhanvi-cars/values.yaml'
        DOCKER_BUILDKIT     = '1'
    }

    stages {
        // ------------------------------------------------------------------
        stage('Plan') {
            steps {
                script {
                    def subject = sh(script: 'git log -1 --pretty=%s', returnStdout: true).trim()
                    if (subject.contains('[skip ci]')) {
                        skip = true
                        currentBuild.result = 'NOT_BUILT'
                        currentBuild.description = 'Release commit — nothing to do'
                        return
                    }

                    sh 'git fetch --quiet --force --tags origin'

                    def base = ''
                    if (env.CHANGE_TARGET) {
                        // Pull request: compare with the target branch
                        sh "git fetch --quiet origin +refs/heads/${env.CHANGE_TARGET}:refs/remotes/origin/${env.CHANGE_TARGET}"
                        base = "origin/${env.CHANGE_TARGET}"
                    } else {
                        // main: compare with the source commit of the last release
                        def lastTag = sh(script: "git describe --tags --match 'release-*' --abbrev=0 HEAD 2>/dev/null || true",
                                         returnStdout: true).trim()
                        if (lastTag) {
                            def src = sh(script: "git tag -l --format='%(contents)' '${lastTag}' | sed -n 's/^source=//p' | head -1",
                                         returnStdout: true).trim()
                            base = src ?: lastTag
                        }
                    }

                    sh "python3 ci/plan.py '${base}' '${params.SERVICES}' plan.json"
                    plan = readJSON(file: 'plan.json')

                    env.IMAGE_TAG = 'sha-' + env.GIT_COMMIT.substring(0, 7)
                    env.PUSH = (env.BRANCH_NAME == 'main') ? 'true' : 'false'

                    def names = plan.services.collect { it.name }
                    currentBuild.description = names ? "${env.IMAGE_TAG}: ${names.join(', ')}" :
                                               (plan.chartChanged ? 'chart only' : 'no changes')

                    if (!plan.deploy) {
                        skip = true
                        currentBuild.result = 'NOT_BUILT'
                    }
                }
            }
        }

        // ------------------------------------------------------------------
        stage('Test') {
            when { expression { !skip && params.RUN_TESTS && plan.services } }
            steps {
                script {
                    def jobs = [:]
                    plan.services.each { s ->
                        def svc = s
                        jobs[svc.name] = {
                            docker.image('node:20-alpine').inside('-e HOME=/tmp -e npm_config_cache=/tmp/.npm') {
                                sh "sh ci/test-service.sh ${svc.context}"
                            }
                        }
                    }
                    parallel jobs
                }
            }
        }

        // ------------------------------------------------------------------
        stage('Build images') {
            when { expression { !skip && plan.services } }
            steps {
                script {
                    def body = {
                        def jobs = [:]
                        plan.services.each { s ->
                            def svc = s
                            jobs[svc.name] = {
                                def image = "${env.DOCKERHUB_NAMESPACE}/jhanvi-cars-${svc.name}"
                                def secret = svc.name == 'frontend' ? '--secret id=frontend_env,src="$FRONTEND_ENV_FILE"' : ''

                                sh """
                                    docker build ${secret} \\
                                      -t ${image}:${env.IMAGE_TAG} -t ${image}:latest \\
                                      ${svc.context}
                                """
                                if (svc.migrationKey) {
                                    sh """
                                        docker build -f ${svc.context}/Dockerfile.migration \\
                                          -t ${image}-migration:${env.IMAGE_TAG} -t ${image}-migration:latest \\
                                          ${svc.context}
                                    """
                                }
                                if (env.PUSH == 'true') {
                                    sh "docker push ${image}:${env.IMAGE_TAG} && docker push ${image}:latest"
                                    if (svc.migrationKey) {
                                        sh "docker push ${image}-migration:${env.IMAGE_TAG} && docker push ${image}-migration:latest"
                                    }
                                }
                            }
                        }
                        parallel jobs
                    }

                    def needsFrontend = plan.services.any { it.name == 'frontend' }

                    if (env.PUSH == 'true') {
                        withCredentials([usernamePassword(credentialsId: 'dockerhub-creds',
                                                          usernameVariable: 'DOCKER_USER',
                                                          passwordVariable: 'DOCKER_TOKEN')]) {
                            sh 'echo "$DOCKER_TOKEN" | docker login -u "$DOCKER_USER" --password-stdin'
                        }
                    }
                    try {
                        if (needsFrontend && env.PUSH == 'true') {
                            withCredentials([file(credentialsId: 'frontend-env', variable: 'FRONTEND_ENV_FILE')]) {
                                body()
                            }
                        } else if (needsFrontend) {
                            // PR build: placeholder key, image is never pushed
                            writeFile file: '.frontend-ci.env', text: 'VITE_GOOGLE_MAPS_API_KEY=ci-placeholder\n'
                            withEnv(["FRONTEND_ENV_FILE=${env.WORKSPACE}/.frontend-ci.env"]) { body() }
                        } else {
                            body()
                        }
                    } finally {
                        if (env.PUSH == 'true') {
                            sh 'docker logout || true'
                        }
                    }
                }
            }
        }

        // ------------------------------------------------------------------
        stage('Release') {
            when { expression { !skip && env.BRANCH_NAME == 'main' } }
            steps {
                script {
                    def paths = []
                    plan.services.each { s ->
                        paths << "images.${s.valuesKey}"
                        if (s.migrationKey) { paths << "images.migrations.${s.migrationKey}" }
                    }
                    def names = plan.services.collect { it.name }.join(' ')
                    env.RELEASE_TAG = "release-${env.BUILD_NUMBER}"

                    withCredentials([usernamePassword(credentialsId: 'github-push',
                                                      usernameVariable: 'GIT_USER',
                                                      passwordVariable: 'GIT_TOKEN')]) {
                        withEnv(["TAG_PATHS=${paths.join(' ')}", "SERVICE_NAMES=${names}"]) {
                            sh '''#!/bin/bash
                                set -euo pipefail

                                # Token comes from the environment, never from the command line or remote URL
                                askpass="$WORKSPACE@tmp/git-askpass.sh"
                                mkdir -p "$WORKSPACE@tmp"
                                printf '%s\\n' '#!/bin/sh' \
                                  'case "$1" in Username*) echo "$GIT_USER" ;; *) echo "$GIT_TOKEN" ;; esac' > "$askpass"
                                chmod 700 "$askpass"
                                export GIT_ASKPASS="$askpass" GIT_TERMINAL_PROMPT=0

                                git config user.name  "Jenkins"
                                git config user.email "jenkins@jhanvicars.in"

                                if [ -n "$TAG_PATHS" ]; then
                                  python3 .github/scripts/set-image-tag.py "$VALUES_FILE" "$IMAGE_TAG" $TAG_PATHS
                                  git --no-pager diff -- "$VALUES_FILE"
                                fi

                                if ! git diff --quiet -- "$VALUES_FILE"; then
                                  git add "$VALUES_FILE"
                                  git commit -m "deploy: ${SERVICE_NAMES} -> ${IMAGE_TAG} [skip ci]"
                                fi

                                pushed=false
                                for attempt in 1 2 3; do
                                  if git push origin HEAD:refs/heads/main; then pushed=true; break; fi
                                  echo "main moved on — rebasing and retrying ($attempt)…"
                                  git fetch --quiet origin main
                                  git rebase FETCH_HEAD
                                done
                                $pushed || { echo "Could not push the image-tag commit to main"; exit 1; }

                                # source= is the commit these images were built from; the next build diffs from it
                                git tag -a "$RELEASE_TAG" -m "source=$GIT_COMMIT" HEAD
                                git push origin "refs/tags/$RELEASE_TAG"

                                {
                                  echo "RELEASE_TAG=$RELEASE_TAG"
                                  echo "RELEASE_COMMIT=$(git rev-parse HEAD)"
                                  echo "SOURCE_COMMIT=$GIT_COMMIT"
                                  echo "IMAGE_TAG=$IMAGE_TAG"
                                  echo "SERVICES=${SERVICE_NAMES:-chart-only}"
                                } > deploy.properties
                                cat deploy.properties
                            '''
                        }
                    }
                    archiveArtifacts artifacts: 'deploy.properties', fingerprint: true
                }
            }
        }
    }

    post {
        always {
            deleteDir()
        }
    }
}
