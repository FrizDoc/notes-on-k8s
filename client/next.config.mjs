/** @type {import('next').NextConfig} */
const nextConfig = {
  reactStrictMode: false,
  output: "standalone",
  // The browser calls /api/*; the Next.js server (inside the cluster) proxies it to the backend.
  async rewrites() {
    return [
      {
        source: "/api/:path*",
        destination: `${process.env.API_INTERNAL_URL || "http://api-service:8086"}/:path*`,
      },
    ];
  },
};

export default nextConfig;
