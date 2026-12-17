export const NFS_NAVIGATION_ITEMS = [
  { id: "ansible", page: "page:ansible", title: "Ansible" },
  { id: "templates", path: "/create", title: "Self-service" },
  {
    id: "execution-environments",
    page: "page:automation-content/ee",
    title: "Execution Environments",
  },
  {
    id: "collections",
    page: "page:automation-content/collections",
    title: "Collections",
  },
  {
    id: "repositories",
    page: "page:automation-content/repositories",
    title: "Git repositories",
  },
  {
    id: "administration",
    title: "Administration",
    placement: "bottom",
    children: [{ id: "rbac", path: "/rbac", title: "RBAC" }],
  },
  {
    id: "settings",
    path: "/settings",
    title: "Settings",
    placement: "bottom",
  },
];

export const NFS_NAVIGATION_TOP_OFFSET = 64;

export function configureNfsNavigation(config) {
  config.portal = {
    ...config.portal,
    navigation: {
      ...config.portal?.navigation,
      topOffset: NFS_NAVIGATION_TOP_OFFSET,
      items: NFS_NAVIGATION_ITEMS,
    },
  };
  return config;
}

export function configureMockAap(config, env = process.env) {
  config.ansible.rhaap.baseUrl = "${AAP_HOST_URL}";
  config.ansible.rhaap.token = "${AAP_TOKEN}";
  if (env.NFS_MOCK_AAP_IDENTITY === "1") {
    // Give the local Guest session the same catalog identity that mock AAP serves.
    const username = env.AAP_MOCK_USERNAME || "user";
    config.auth.providers.guest = {
      ...config.auth.providers.guest,
      userEntityRef: `user:default/${username.toLowerCase()}`,
    };
  }
  for (const environment of ["development", "production"]) {
    Object.assign(config.auth.providers.rhaap[environment], {
      host: "${AAP_PUBLIC_URL}",
      tokenHost: "${AAP_HOST_URL}",
      clientId: "${OAUTH_CLIENT_ID}",
      clientSecret: "${OAUTH_CLIENT_SECRET}",
    });
  }
  return config;
}

export function mockAapInternalUrl(env = process.env) {
  const configured = env.AAP_HOST_URL?.replace(/\/$/, "");
  const localAliases = [
    "http://host.containers.internal:8099",
    "http://localhost:8099",
    "http://127.0.0.1:8099",
  ];
  if (configured && !localAliases.includes(configured)) return "${AAP_HOST_URL}";
  return "http://aap-mock:8099";
}

export function mockAapServiceEnvironment() {
  return {
    AAP_PUBLIC_URL: "${AAP_PUBLIC_URL:-http://localhost:8099}",
    AAP_TOKEN: "${AAP_TOKEN:-local-mock-token}",
    OAUTH_CLIENT_ID: "${OAUTH_CLIENT_ID:-portal-local-mock}",
    OAUTH_CLIENT_SECRET: "${OAUTH_CLIENT_SECRET:-portal-local-mock-secret}",
  };
}
