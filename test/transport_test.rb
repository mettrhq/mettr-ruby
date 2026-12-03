# frozen_string_literal: true

require_relative "test_helper"
require "socket"

class TransportTest < Minitest::Test
  # A tiny HTTP server: answers each request with the status its path names.
  def setup
    @server = TCPServer.new("127.0.0.1", 0)
    @thread = Thread.new do
      loop do
        socket = @server.accept
        request_line = socket.gets.to_s
        length = 0
        while (line = socket.gets) && line != "\r\n"
          length = line.split(":", 2).last.to_i if line.downcase.start_with?("content-length")
        end
        socket.read(length) if length.positive?
        status = request_line.split[1].delete_prefix("/").to_i
        status = 200 if status.zero?
        socket.write("HTTP/1.1 #{status} X\r\nLocation: http://127.0.0.1:1/\r\nContent-Length: 6\r\nConnection: close\r\n\r\nscript")
        socket.close
      end
    rescue IOError
      nil
    end
  end

  def teardown
    @server.close
    @thread.join(1)
  end

  def base
    "http://127.0.0.1:#{@server.addr[1]}"
  end

  def test_posts_and_answers_the_status
    assert_equal 202, Mettr::Transport.new.post("#{base}/202", "{}", {"Authorization" => "Bearer sk"}, 2)
    assert_equal 422, Mettr::Transport.new.post("#{base}/422", "{}", {}, 2)
  end

  def test_a_redirect_is_answered_never_followed
    assert_equal 301, Mettr::Transport.new.post("#{base}/301", "{}", {}, 2)
  end

  def test_gets_a_text
    assert_equal [200, "script"], Mettr::Transport.new.get("#{base}/script.js", 2)
  end

  def test_nothing_to_reach_is_zero
    assert_equal 0, Mettr::Transport.new.post("http://127.0.0.1:1/", "{}", {}, 0.5)
    assert_equal [0, ""], Mettr::Transport.new.get("not a url", 0.5)
  end
end
