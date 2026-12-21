// Teste de carga do Keycloak: logins OIDC pelo grant "password".
//
// Cada iteração simula um usuário que:
//   1. faz login (pede um token)       -> evento "login" no Keycloak
//   2. consulta os próprios dados      -> /userinfo
//   3. renova o token                  -> refresh_token
//   4. faz logout                      -> encerra a sessão
// Uma parte das iterações (FAIL_RATIO) tenta logar com usuário inexistente,
// para gerar falhas de login, como num ataque.
//
// Uso:
//   KC_URL=https://keycloak.<IP>.nip.io KC_PASSWORD='...' k6 run scripts/k6/keycloak-login.js

import http from "k6/http";
import { check, sleep } from "k6";
import { Counter } from "k6/metrics";

const KC_URL = __ENV.KC_URL;
const REALM = __ENV.KC_REALM || "demo";
const CLIENT_ID = __ENV.KC_CLIENT_ID || "k6-loadtest";
const USERNAME = __ENV.KC_USERNAME || "test-user";
const PASSWORD = __ENV.KC_PASSWORD;
const FAIL_RATIO = Number(__ENV.FAIL_RATIO || 0.1);

const OIDC = `${KC_URL}/realms/${REALM}/protocol/openid-connect`;

// Contadores que aparecem no resumo final do k6
const loginsOk = new Counter("logins_ok");
const loginsFailedOnPurpose = new Counter("logins_failed_on_purpose");

export const options = {
  // Rampa: sobe até 10 usuários simultâneos, segura, e desce.
  stages: [
    { duration: "2m", target: 5 },
    { duration: "4m", target: 10 },
    { duration: "2m", target: 0 },
  ],
  // Critérios de aprovação: se falharem, o k6 termina com código de erro.
  thresholds: {
    http_req_failed: ["rate<0.01"], // menos de 1% de erro inesperado
    "http_req_duration{name:login}": ["p(95)<1000"], // login p95 abaixo de 1s
    "http_req_duration{name:userinfo}": ["p(95)<300"],
    checks: ["rate>0.99"],
  },
};

export function setup() {
  if (!KC_URL || !PASSWORD) {
    throw new Error("Defina KC_URL e KC_PASSWORD (variáveis de ambiente).");
  }
}

function form(params) {
  return {
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    ...params,
  };
}

export default function () {
  // Uma parte das iterações simula um atacante com usuário inexistente.
  if (Math.random() < FAIL_RATIO) {
    const res = http.post(
      `${OIDC}/token`,
      {
        grant_type: "password",
        client_id: CLIENT_ID,
        username: `atacante-${__VU}-${__ITER}`,
        password: "errada",
      },
      form({
        tags: { name: "login_invalid" },
        // Credencial inválida responde 400 (invalid_grant, padrão OAuth).
        // É o resultado esperado aqui: não conta como erro do teste.
        responseCallback: http.expectedStatuses(400),
      }),
    );
    check(res, {
      "login inválido recusado (400 invalid_grant)": (r) =>
        r.status === 400 && r.json("error") === "invalid_grant",
    });
    loginsFailedOnPurpose.add(1);
    sleep(1);
    return;
  }

  // 1. Login
  const login = http.post(
    `${OIDC}/token`,
    {
      grant_type: "password",
      client_id: CLIENT_ID,
      username: USERNAME,
      password: PASSWORD,
      scope: "openid",
    },
    form({ tags: { name: "login" } }),
  );
  const ok = check(login, {
    "login 200": (r) => r.status === 200,
    "recebeu access_token": (r) => r.status === 200 && !!r.json("access_token"),
  });
  if (!ok) {
    sleep(1);
    return;
  }
  loginsOk.add(1);
  const tokens = login.json();

  sleep(1);

  // 2. Userinfo
  const info = http.get(`${OIDC}/userinfo`, {
    headers: { Authorization: `Bearer ${tokens.access_token}` },
    tags: { name: "userinfo" },
  });
  check(info, { "userinfo 200": (r) => r.status === 200 });

  sleep(1);

  // 3. Refresh
  const refresh = http.post(
    `${OIDC}/token`,
    {
      grant_type: "refresh_token",
      client_id: CLIENT_ID,
      refresh_token: tokens.refresh_token,
    },
    form({ tags: { name: "refresh" } }),
  );
  check(refresh, { "refresh 200": (r) => r.status === 200 });
  const refreshToken =
    refresh.status === 200
      ? refresh.json("refresh_token")
      : tokens.refresh_token;

  // 4. Logout: encerra a sessão para não acumular sessões no Keycloak.
  const logout = http.post(
    `${OIDC}/logout`,
    { client_id: CLIENT_ID, refresh_token: refreshToken },
    form({ tags: { name: "logout" } }),
  );
  check(logout, { "logout 204": (r) => r.status === 204 });

  sleep(1);
}
