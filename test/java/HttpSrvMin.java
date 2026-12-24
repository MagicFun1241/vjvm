import java.io.*;
import java.net.ServerSocket;
import java.net.Socket;

public class HttpSrvMin {
	public static void main(String[] args) throws Exception {
		int port = Integer.parseInt(args[0]);
		ServerSocket ss = new ServerSocket(port);
		System.out.println("listening on " + port);
		System.out.flush();
		while (true) {
			Socket s = ss.accept();
			System.out.println("accepted");
			OutputStream os = s.getOutputStream();
			os.write("HTTP/1.0 200 OK\r\nContent-Length: 3\r\n\r\nhi\n".getBytes());
			os.flush();
			System.out.println("wrote, sleeping");
			Thread.sleep(1000);
			s.close();
			System.out.println("served");
		}
	}
}
