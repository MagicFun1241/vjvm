import java.io.*;
import java.net.ServerSocket;
import java.net.Socket;

// Minimal HTTP/1.0-style server: thread-per-connection, one small response
// per request. Identical source runs under java and vjvm.
public class HttpSrv {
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
                    StringBuilder req = new StringBuilder();
                    int c;
                    while ((c = in.read()) != -1) {
                        req.append((char) c);
                        if (req.length() >= 4 && req.charAt(req.length() - 1) == '\n'
                            && req.charAt(req.length() - 2) == '\r'
                            && req.charAt(req.length() - 3) == '\n'
                            && req.charAt(req.length() - 4) == '\r') {
                            break;
                        }
                        // header-less fast path: end of first line alone also
                        // suffices for k6-style GET with no extra headers
                        if (req.length() >= 2 && req.charAt(req.length() - 1) == '\n'
                            && req.charAt(req.length() - 2) == '\r') {
                            break;
                        }
                    }
                    OutputStream os = s.getOutputStream();
                    os.write("HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\nContent-Length: ".getBytes());
                    os.write(String.valueOf(BODY.length).getBytes());
                    os.write("\r\nConnection: close\r\n\r\n".getBytes());
                    os.write(BODY);
                    os.flush();
                    s.close();
                } catch (Throwable t) {
                    // connection errors are expected under load
                }
            }).start();
        }
    }
}
