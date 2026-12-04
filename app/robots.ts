import type { MetadataRoute } from 'next'

const siteUrl = 'https://plaenc.vercel.app'

export default function robots(): MetadataRoute.Robots {
  return {
    rules: {
      userAgent: '*',
      allow: ['/inicio', '/login', '/terminos', '/privacidad', '/seguridad', '/soporte', '/sitemap.xml', '/_next/static/'],
      disallow: ['/', '/api/'],
    },
    sitemap: `${siteUrl}/sitemap.xml`,
    host: siteUrl,
  }
}
