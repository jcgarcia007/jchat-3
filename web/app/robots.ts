import type { MetadataRoute } from "next";

export default function robots(): MetadataRoute.Robots {
  return {
    rules: [
      {
        userAgent: "*",
        allow: "/",
        disallow: ["/dashboard/", "/super-admin/", "/api/", "/auth/", "/c/", "/t/", "/terminal", "/o/", "/r/"],
      },
    ],
    sitemap: "https://jchat.cloud/sitemap.xml",
  };
}
