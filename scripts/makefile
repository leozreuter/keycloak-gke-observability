run-k6:
	docker run --rm -v "$(PWD)/k6:/s:ro" -e KC_URL -e KC_PASSWORD grafana/k6:2.4.0 run /s/keycloak-login.js

no-fail-k6:
	docker run --rm -v "$(PWD)/k6:/s:ro" -e KC_URL -e KC_PASSWORD -e FAIL_RATIO=0 grafana/k6:2.4.0 run /s/keycloak-login.js

smoke-k6:
	docker run --rm -v "$(PWD)/k6:/s:ro" -e KC_URL -e KC_PASSWORD -e FAIL_RATIO=0 grafana/k6:2.4.0 run --vus 1 --iterations 3 /s/keycloak-login.js
