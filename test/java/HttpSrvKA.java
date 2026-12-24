import java.io.*;
import java.net.ServerSocket;
import java.net.Socket;

// Keep-alive HTTP/1.1 server: thread-per-connection with a per-connection
// request loop (persistent connections). GET-only: k6 sends no body, so
// requests end at the first \r\n\r\n (or bare \r\n fast path) — no
// Content-Length body draining. Identical source runs under java and vjvm.
public class HttpSrvKA {
    static final byte[] BODY = "hello from the server\n".getBytes();

    public static void main(String[] args) throws Exception {
        int port = args.length > 0 ? Integer.parseInt(args[0]) : 8090;
        ServerSocket ss = new ServerSocket(port);
        System.out.println("listening on " + port);
        System.out.flush();
        while (true) {
            Socket s = ss.accept();
            new Thread(() -> {
                try {
                    InputStream in = s.getInputStream();
                    OutputStream os = s.getOutputStream();
                    StringBuilder req = new StringBuilder();
                    boolean closeAfter = false;
                    while (true) {
                        int c = in.read();
                        if (c == -1) {
                            break;
                        }
                        req.append((char) c);
                        int n = req.length();
                        boolean end = n >= 4 && req.charAt(n - 1) == '\n'
                            && req.charAt(n - 2) == '\r'
                            && req.charAt(n - 3) == '\n'
                            && req.charAt(n - 4) == '\r';
                        if (!end && n >= 2 && req.charAt(n - 1) == '\n'
                            && req.charAt(n - 2) == '\r') {
                            // header-less fast path (k6-style GET)
                            end = true;
                        }
                        if (end) {
                            String r = req.toString();
                            closeAfter = r.contains("Connection: close")
                                || r.contains("Connection: Close");
                            os.write("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: ".getBytes());
                            os.write(String.valueOf(BODY.length).getBytes());
                            os.write(closeAfter ? "\r\nConnection: close\r\n\r\n".getBytes()
                                : "\r\nConnection: keep-alive\r\n\r\n".getBytes());
                            os.write(BODY);
                            os.flush();
                            req.setLength(0);
                            if (closeAfter) {
                                break;
                            }
                        }
                    }
                    s.close();
                } catch (Throwable t) {
                    // connection errors are expected under load
                }
            }).start();
        }
    }
}
