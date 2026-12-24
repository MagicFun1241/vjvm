import java.io.*;

public class JResMin {
	public static void main(String[] args) throws Exception {
		File f = new File("jres_res/res_a.txt");
		FileOutputStream out = new FileOutputStream(f);
		byte[] b = "hello-resource".getBytes();
		System.out.println("len=" + b.length);
		out.write(b);
		System.out.println("wrote");
		out.close();
		System.out.println("closed=" + f.length());
	}
}
