public class Oop {
    static class Animal {
        String name;
        Animal(String name) { this.name = name; }
        String speak() { return "..."; }
        String describe() { return name + " says " + speak(); }
    }
    static class Dog extends Animal implements Pet {
        Dog(String name) { super(name); }
        String speak() { return "Woof"; }
    }
    static class Cat extends Animal {
        Cat(String name) { super(name); }
        String speak() { return "Meow"; }
    }
    interface Pet { default String petName() { return "pet"; } }
    public static void main(String[] args) {
        Animal[] zoo = { new Dog("Rex"), new Cat("Tom"), new Animal("Blob") };
        for (Animal a : zoo) {
            System.out.println(a.describe());
        }
        Object d = zoo[0];
        System.out.println(d instanceof Dog);
        System.out.println(d instanceof Cat);
        Pet p = (Pet) zoo[0];
        System.out.println(p.petName());
        try {
            Pet q = (Pet) zoo[1];
            System.out.println(q.petName());
        } catch (ClassCastException e) {
            System.out.println("cce caught");
        }
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < 5; i++) sb.append(i).append(',');
        System.out.println(sb.toString());
        System.out.println(sb.reverse().toString());
        int[][] grid = new int[3][4];
        grid[2][3] = 42;
        System.out.println(grid[2][3] + " " + grid[0][0] + " " + grid.length);
        String[] words = "a,b,,c".split(",");
        System.out.println(words.length + ":" + words[0] + ":" + words[2]);
        System.out.println("Hello".toUpperCase() + " " + "  pad  ".trim());
        System.out.println(String.valueOf(42) + String.valueOf(true) + String.valueOf('x'));
    }
}
