import java.io.*;
import java.net.ServerSocket;
import java.net.Socket;

// Profiling variant of HttpSrv: identical request path, exits cleanly after
// N served connections so the V profiler (-profile) can dump its report.
public class ProfHttp {
    static final byte[] BODY = "hello from the server\n".getBytes();
    static volatile int served = 0;

    public static void main(String[] args) throws Exception {
        int port = Integer.parseInt(args[0]);
        int max = Integer.parseInt(args[1]);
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
                    served++;
                    if (served >= max) {
                        System.exit(0);
                    }
                } catch (Throwable t) {
                    // connection errors are expected under load
                }
            }).start();
        }
    }
}
