import java.io.*;
import java.net.ServerSocket;
import java.net.Socket;

// Bulk-I/O variant of the keep-alive server: one read([B) per request and a
// single buffered write+flush per response — no per-byte loop. Isolates
// per-byte dispatch cost from I/O scheduling cost.
public class HttpSrvBulk {
    static final byte[] BODY = "hello from the server\n".getBytes();

    public static void main(String[] args) throws Exception {
        int port = args.length > 0 ? Integer.parseInt(args[0]) : 8090;
        ServerSocket ss = new ServerSocket(port);
        System.out.println("listening on " + port);
        System.out.flush();
        byte[] hdr = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 22\r\nConnection: keep-alive\r\n\r\n".getBytes();
        byte[] inb = new byte[4096];
        while (true) {
            Socket s = ss.accept();
            new Thread(() -> {
                try {
                    InputStream in = s.getInputStream();
                    OutputStream os = s.getOutputStream();
                    while (true) {
                        int n = in.read(inb);
                        if (n <= 0) {
                            break;
                        }
                        os.write(hdr);
                        os.write(BODY);
                        os.flush();
                    }
                    s.close();
                } catch (Throwable t) {
                    // connection errors are expected under load
                }
            }).start();
        }
    }
}
