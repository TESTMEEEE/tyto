# Tyto 
[Semantic Version](https://semver.org/) v0.1.0

Tyto, tyto, tyto-lang, or the tyto programming language is a simple programming
language that compiles to WASM Bytecode.

## Memory model 

Values are tagged by their respective type on the heap.
`1: Number`
`2: String`
`3: Bool`
`0: Nil`

Right now the only dynamic allocations happen during `makeHostToString` via `app.js`.

For this we reserve a scratch page (2^16 = 65536) 
at the end of memory for any dynamic string allocations.

For each alloaction, we bump the offset into this page, bump allocator.
This simple allocation scheme will stay consistent until [## Types] are 
implemented and we may require something else.

## Expressions

Expressions are parsed following this precedence:

1. or 
2. and 
3. `==` `!=`
4. `>` `>=` `<` `<=`
5. `+` `-`
6. `*` `/`
7. `%` (modulo)
8. `~` `-` `+` `!`
9. `^` (power)
10. Literals `true, false, integer, string`
Function Calls `call double(2)`

`and` and `or` do not preform 
[Short Circuit Evaluation](https://en.wikipedia.org/wiki/Short-circuit_evaluation)
But plan to in the future.

## Scoping

Scoping is best understood with the example

```tyto
// global variables
x := 1

function foo()
	// local `x` shadows the global value for this scope.
	local x := 2 
	assert x == 2 
end function

assert x == 1

function bar()
	// This will modify the global variable `x`
	x := 3
	assert x == 3
end function

assert x == 3
```

Variables are global by default, to create a local variable that shadows
a global variable use the `local` keyword.

## Assignment

Use `:=` to bind a new value to an expression.

`x := 1`
`y := "Hello Tyto"`

## Control Flow 

### For

For loops have the same shape as C.

Specify the initialization with `i := initialization`

This is required to be followed by a comma `,` and the termination expression.

So `for i := 0, 10` will set `i` to `0` initially up to `10` inclusive.

By default the step expression is `1`.
`for i := 0, 10` and `for i := 0, 10, 1` are the same.
but
`for i := 0, 10, 2 do ...`  would count all even numbers up to `10`.

```tyto
for i := 0, 3, 1 do
	x := call add(i, 1)
end for
```

### While

While loops are like C.
They loop until the loop condition expression returns `false`

```tyto
i := 0
while i < 3 do
	i := i + 1
end while
```

### If 

If expressions are similar to Lua as they use the `elseif` keyword

```tyto
x := 1 + 2 * 3

if x == 7 then
	y := x + 1
elseif x == 10 then
	y := x + 2
else
	y := x + 3
end if
```

### Return

`return` is like C.
`return` may only be used inside functions.
functions are only able to return one value. This will not change in future.

```
function add(a, b)
  return a + b
end function

function greet(name)
  println "hi, " + name
  return 0
end function

println call add(20, 22)
call greet("browser")
```

Functions are not first class values they cannot be assigned or returned. 
(Planned in [# Future]).

```
// this is not valid tyto
function double(x)
    return x * 2
end function
function apply(f, x)
    return call f(x)
end function

d := double // error 
println call apply(d, 2) // error
```

# Future

Further revisions of the language will add these features:

## Higher order functions
```
function double(x)
    return x * 2
end function
function apply(f, x)
    return call f(x)
end

dbl := double
println call apply(dbl, 2) // expected 4
```

## Types
Inspired by Gleam!
```
// Record Pattern matching
type Fish {
    Starfish(name: String, color: String)
    JellyFish(name: String)
}
type IceCream {
    IceCream(flavor: String)
}
function whatFish(fish: Fish)
    match fish
    case Starfish(_, color) then println "Starfish " color
    case JellyFish(name) then println "JellyFish " +
    end match
end function
```
```
// enums
type Season is {
    Spring,
    Summer,
    Winter,
    Fall,
}
function weather(season: Season) -> String
    match season
    case Spring then "Mild"
    case Summer then "Hot"
    case Winter then "Chilly"
    case Fall then "Sweater Weather"
    end match
end function
```
```
// sum types.
type Weapon is {
    Melee(damage: Int),
    Ranged(minRange: Int, maxRange: Int)
}

// optional type annotations for both return and parameters.
function attack(
    weapon: Weapon,
    monster,
    distance) 

    is_in_range := match weapon
    case Melee(dmg) then (distance == 1)
    case Ranged(min, max) then (distance >= min and distance <= max)
    end match;

    if !is_in_range then
        call println "Out of range"
        return
    end if;

    var damage = match weapon
    case Melee(dmg) then call randn(dmg)
    case Ranged(min, max) then max - min
    end match;

    if monster.health <= damage then
        call println "Monster is dead!!"
        monster.health = 0
    else
        call println "You wound the monster."
        monster.health = monster.health - damage
    end if;
end function;
```













