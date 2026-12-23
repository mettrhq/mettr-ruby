# frozen_string_literal: true

require "ipaddr"

module Mettr
  # The visitor's address, not the edge node relaying the request.
  module IP
    NETWORKS = Contract::CLOUDFLARE.map { |cidr| IPAddr.new(cidr) }.freeze

    module_function

    # Behind Cloudflare, the address the request came from (the relay) is a
    # Cloudflare node: every visitor would be placed where the node is, and
    # would become a new visitor whenever Cloudflare routed them through
    # another. CF-Connecting-IP names the address Cloudflare took the request
    # from, and counts only when the request came from Cloudflare: one sent
    # to the server directly could name any address.
    def visitor(relay, connecting)
      source = parse(relay)
      return (relay.nil? || relay.empty?) ? nil : relay if source.nil?

      if connecting && cloudflare?(relay)
        visitor = parse(connecting)
        return visitor.to_s unless visitor.nil?
      end

      source.to_s
    end

    # Whether Cloudflare relayed the request, so its headers can be believed.
    def cloudflare?(relay)
      source = parse(relay)
      !source.nil? && NETWORKS.any? { |network| network.family == source.family && network.include?(source) }
    end

    # Whether Cloudflare's word on the visitor's place counts: it relayed the
    # request, or the relay is the visitor's address already (Rails's
    # remote_ip, trust_forwarded), so that the two agree. Sent past
    # Cloudflare, such a request could misplace only its own sender.
    def placed_by_cloudflare?(relay, connecting)
      source = parse(relay)
      !source.nil? && (cloudflare?(relay) || source == parse(connecting))
    end

    # The first address of X-Forwarded-For: the client, as the proxies saw it.
    def forwarded_for(header)
      first = header.to_s.split(",").first.to_s.strip
      parse(first).nil? ? nil : first
    end

    # An IPv4 address as a dual-stack socket gives it (::ffff:203.0.113.7)
    # is the IPv4 address: placed, hashed and matched as one.
    def parse(address)
      return nil if address.nil? || address.strip.empty?

      parsed = IPAddr.new(address.strip.split("%").first)
      parsed.ipv4_mapped? ? parsed.native : parsed
    rescue IPAddr::Error
      nil
    end
  end
end
