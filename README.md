# Keycloak GKE Observability

Projeto de implantação da aplicação open source Keycloak em um cluster Google Kubernetes Engine (GKE), utilizando infraestrutura como código (Terraform) e práticas de observabilidade e segurança.

### Objetivo

Demonstrar a implantação e operação de uma solução de gerenciamento de identidade e acesso (IAM) em ambiente Kubernetes na nuvem, explorando conceitos de DevOps, Cloud Native e monitoramento.

### Tecnologias

- **Keycloak**: gerenciamento de identidade e acesso.
- **Google Cloud Platform (GCP)**: infraestrutura em nuvem.
- **Google Kubernetes Engine (GKE)**: orquestração de containers.
- **Terraform**: provisionamento de infraestrutura como código.
- **Cloudflare** (Tunnel, DNS, TLS): entrada pública sem expor o cluster.
- **Prometheus**: coleta de métricas.
- **Grafana**: visualização e monitoramento.
- **Loki** e **Grafana Alloy**: coleta e consulta de logs.
- **Cloud SQL (PostgreSQL)**: banco de dados do Keycloak.
- **External Secrets Operator** + **Secret Manager**: segredos fora do repositório.
- **Helm**: instalação dos componentes de observabilidade e do External Secrets.
- **GitHub Actions** com **Checkov** e **Trivy**: verificação de segurança do código e das imagens a cada push.

### Escopo do projeto

- Provisionamento de infraestrutura na GCP utilizando Terraform.
- Implantação do Keycloak no GKE.
- Configuração de observabilidade e monitoramento.
- Monitoramento de disponibilidade, desempenho e recursos.
- Implementação de boas práticas de segurança.
- Documentação da arquitetura e das decisões técnicas.

### Estrutura do repositório

```
├── .github/workflows/         # CI de segurança (Checkov, Trivy, terraform validate)
├── docs/                      # Documentação e arquitetura
├── infrastructure/terraform/  # Infraestrutura como código (Terraform)
├── k8s/                       # Manifestos Kubernetes
├── observability/             # Configurações de monitoramento
└── scripts/                   # helm-install.sh (charts Helm) e teste de carga k6
```

### Documentação

| Documento                                | Conteúdo                                                              |
| ---------------------------------------- | --------------------------------------------------------------------- |
| [Arquitetura](docs/architecture.md)      | Diagrama, componentes, rede e namespaces                              |
| [Infraestrutura](docs/infrastructure.md) | Terraform: recursos, como aplicar, outputs                            |
| [Kubernetes](docs/k8s.md)                | Namespaces, charts Helm, Keycloak, Cloudflare Tunnel, NetworkPolicies |
| [Observabilidade](docs/observability.md) | O que é monitorado, dashboards e alertas                              |
| [Segurança](docs/security.md)            | Medidas por camada e riscos conhecidos                                |
