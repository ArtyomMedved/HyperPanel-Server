require 'base64'
require 'io/console'
require 'openssl'
require 'socket'
require 'timeout'

host, machine = ARGV
$stdin.binmode
$stdout.binmode

begin
  raise 'Use the SSH command shown in HyperPanel.' unless
    host.to_s.match?(/\A[a-z0-9][a-z0-9.-]*\.ts\.net\z/) &&
    machine.to_s.match?(/\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/i)
  terminal = IO.console
  raise 'Open this command in Terminal.' unless terminal
  password = terminal.getpass('HyperPanel password: ')
  raise 'No HyperPanel password entered.' if password.nil? || password.empty?
  authorization = Base64.strict_encode64("hyperpanel:#{password}")
  password.clear

  tcp = Socket.tcp(host, 443, connect_timeout: 8)
  context = OpenSSL::SSL::SSLContext.new
  context.set_params
  tls = OpenSSL::SSL::SSLSocket.new(tcp, context)
  tls.hostname = host
  tls.sync_close = true
  Timeout.timeout(10) do
    tls.connect
    tls.post_connection_check(host)
    tls.write("GET /ssh/#{machine} HTTP/1.1\r\nHost: #{host}\r\n" \
              "Connection: Upgrade\r\nUpgrade: hyperpanel-ssh\r\n" \
              "Authorization: Basic #{authorization}\r\n\r\n")
    authorization.clear
    status = tls.gets
    unless status.to_s.match?(/\AHTTP\/1\.1 101 /)
      reason = {
        '401' => 'Incorrect HyperPanel password.',
        '403' => 'SSH tunnel is disabled for this VM or access is denied.',
        '404' => 'VM not found.',
        '503' => 'VM is off, SSH is unavailable, or the tunnel is busy.'
      }
      code = status.to_s.split[1]
      raise "HTTPS tunnel refused (#{code || 'no response'}). #{reason[code]}"
    end
    headers = {}
    loop do
      line = tls.gets
      raise 'Incomplete HTTPS response.' if line.nil?
      break if line == "\r\n"
      name, value = line.split(':', 2)
      headers[name.downcase] = value.to_s.strip
    end
    raise 'Unexpected HTTPS tunnel protocol.' unless headers['upgrade'] == 'hyperpanel-ssh'
  end

  upload = Thread.new do
    begin
      loop { tls.write($stdin.readpartial(16_384)) }
    rescue EOFError, IOError, SystemCallError, OpenSSL::SSL::SSLError
      tls.close unless tls.closed?
    end
  end
  begin
    loop do
      $stdout.write(tls.readpartial(16_384))
      $stdout.flush
    end
  rescue EOFError
    # Guest finished the SSH connection.
  ensure
    upload.kill
    tls.close unless tls.closed?
  end
rescue StandardError => error
  warn "HyperPanel SSH: #{error.message}"
  exit 1
end
