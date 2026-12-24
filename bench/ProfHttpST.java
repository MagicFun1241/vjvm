import java.io.*;
import java.net.ServerSocket;
import java.net.Socket;

// Single-threaded profiling variant of HttpSrv: identical request path but
// handled inline (no per-connection thread), exits cleanly after N served
// connections so the V profiler (-profile) can dump its report.
public class ProfHttpST {
    static final byte[] BODY = "hello from the server\n".getBytes();
    static int served = 0;

    public static void main(String[] args) throws Exception {
        int port = Integer.parseInt(args[0]);
        int max = Integer.parseInt(args[1]);
        ServerSocket ss = new ServerSocket(port);
        System.out.println("listening on " + port);
        System.out.flush();
        byte[] hdr1 = "HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\nContent-Length: ".getBytes();
        byte[] hdr2 = "\r\nConnection: close\r\n\r\n".getBytes();
        byte[] lenb = String.valueOf(BODY.length).getBytes();
        while (served < max) {
            Socket s = ss.accept();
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
                os.write(hdr1);
                os.write(lenb);
                os.write(hdr2);
                os.write(BODY);
                os.flush();
                s.close();
                served++;
            } catch (Throwable t) {
                // connection errors are expected under load
            }
        }
        System.exit(0);
    }
}
