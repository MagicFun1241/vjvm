import java.io.*;
import java.net.ServerSocket;
import java.net.Socket;

public class SockReadMin {
	public static void main(String[] args) throws Exception {
		ServerSocket ss = new ServerSocket(8110);
		System.out.println("listening");
		System.out.flush();
		Socket s = ss.accept();
		System.out.println("accepted");
		System.out.flush();
		InputStream in = s.getInputStream();
		System.out.println("stream");
		System.out.flush();
		int c1 = in.read();
		System.out.println("c1=" + c1);
		System.out.flush();
		int c2 = in.read();
		System.out.println("c2=" + c2);
		s.close();
		ss.close();
	}
}
